package main

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"testing"
	"testing/synctest"
	"time"
)

// settingsDecls:测试里常用的那一组设置项:一个必填的 text、一个可不填的 text、两个 secret。
func settingsDecls() []any {
	return []any{
		map[string]any{"name": "server", "type": "text", "label": "Server address", "placeholder": "http://127.0.0.1:8080", "required": true},
		map[string]any{"name": "library", "type": "text", "label": "Library"},
		map[string]any{"name": "token", "type": "secret", "label": "Access token", "description": "From the server's admin page"},
		map[string]any{"name": "apiKey", "type": "secret", "label": "API key"},
	}
}

// settingsFixture:声明了 settingsDecls 的清单,用户填的是 values(text)和 secrets(钥匙串里的)。
func settingsFixture(t *testing.T, values, secrets map[string]string) (*pluginManifest, *pluginSettings, *pluginSecrets) {
	t.Helper()
	m := rpcTestManifest(t, map[string]any{
		"hosts":    []string{"lyrics.example", "*.cdn.example", "http://plain.example", "http://localhost:8080", "https://lyrics.example:8443"},
		"settings": settingsDecls(),
	})
	user := &pluginUserSettings{Values: values, Secrets: map[string]string{}}
	for name := range secrets {
		user.Secrets[name] = "rev-1"
	}
	settings := newPluginSettings(m, user)
	read := func() (map[string]string, error) { return secrets, nil }
	return m, settings, newPluginSecrets(m.sourceName(), m, settings, read, nil)
}

// 清单 settings 的校验:最多 8 项;name 不重复、合命名规则;type 只有 text / secret;label 必填;别的可省。
func TestPluginManifestSettings(t *testing.T) {
	m := rpcTestManifest(t, map[string]any{"settings": settingsDecls()})
	want := []pluginSettingDecl{
		{Name: "server", Type: pluginSettingText, Label: "Server address", Placeholder: "http://127.0.0.1:8080", Required: true},
		{Name: "library", Type: pluginSettingText, Label: "Library"},
		{Name: "token", Type: pluginSettingSecret, Label: "Access token", Description: "From the server's admin page"},
		{Name: "apiKey", Type: pluginSettingSecret, Label: "API key"},
	}
	if !slices.Equal(m.Settings, want) {
		t.Errorf("解析出的设置项:\n%+v\n期望\n%+v", m.Settings, want)
	}
	if got := m.secretNames(); !slices.Equal(got, []string{"token", "apiKey"}) {
		t.Errorf("secret 项的名字:%v", got)
	}
	if none := rpcTestManifest(t, nil); none.Settings != nil || none.secretNames() != nil {
		t.Errorf("没写 settings 的清单不该有设置项:%+v", none.Settings)
	}
	item := func(patch map[string]any) map[string]any {
		base := map[string]any{"name": "server", "type": "text", "label": "Server"}
		for k, v := range patch {
			if v == nil {
				delete(base, k)
			} else {
				base[k] = v
			}
		}
		return base
	}
	many := make([]any, pluginManifestMaxSettings+1)
	for i := range many {
		many[i] = item(map[string]any{"name": fmt.Sprintf("s%d", i)})
	}
	for name, settings := range map[string]any{
		"不是数组":              map[string]any{"name": "x"},
		"项不是对象":             []any{"server"},
		"项是 null":           []any{nil},
		"超过 8 项":            many,
		"没有 name":           []any{item(map[string]any{"name": nil})},
		"name 以数字开头":        []any{item(map[string]any{"name": "1st"})},
		"name 带空格":          []any{item(map[string]any{"name": "my token"})},
		"name 带右花括号":        []any{item(map[string]any{"name": "a}}b"})},
		"name 超过 32 个字符":    []any{item(map[string]any{"name": "a" + strings.Repeat("b", 32)})},
		"name 重复":           []any{item(nil), item(map[string]any{"type": "secret"})},
		"没有 type":           []any{item(map[string]any{"type": nil})},
		"type 不认识":          []any{item(map[string]any{"type": "password"})},
		"没有 label":          []any{item(map[string]any{"label": nil})},
		"label 是空白":         []any{item(map[string]any{"label": "  "})},
		"label 太长":          []any{item(map[string]any{"label": strings.Repeat("长", pluginSettingLabelMaxRunes+1)})},
		"label 带换行":         []any{item(map[string]any{"label": "a\nb"})},
		"description 不是字符串": []any{item(map[string]any{"description": 1})},
		"description 太长":    []any{item(map[string]any{"description": strings.Repeat("d", pluginSettingDescriptionMaxRunes+1)})},
		"placeholder 太长":    []any{item(map[string]any{"placeholder": strings.Repeat("p", pluginSettingPlaceholderMaxRunes+1)})},
		"required 不是布尔值":    []any{item(map[string]any{"required": "yes"})},
		"required 是数字":      []any{item(map[string]any{"required": 1})},
		"type 是 secret 但大写": []any{item(map[string]any{"type": "Secret"})},
		"name 是数字":          []any{item(map[string]any{"name": 7})},
		"label 是数字":         []any{item(map[string]any{"label": 7})},
		"placeholder 带控制字符": []any{item(map[string]any{"placeholder": "a\tb"})},
		"description 带控制字符": []any{item(map[string]any{"description": "a\u0000b"})},
		"八项里第二项的 name 不合规则": []any{item(nil), item(map[string]any{"name": "-x"})},
	} {
		raw, _ := json.Marshal(pluginFixtureManifest("org.example.settings", map[string]any{"settings": settings}))
		_, _, err := parsePluginManifest(raw, pluginManifestOptions{})
		var invalid *pluginManifestError
		if !errors.As(err, &invalid) || invalid.Rule != pluginManifestRuleSettings {
			t.Errorf("%s:该按 settings 拒,得到 %v", name, err)
		}
	}
	// 合规的边界:恰好 8 项、名字 32 个字符、label 60 个字符、required 写成 null、项里多出不认识的键。
	edge := make([]any, pluginManifestMaxSettings)
	for i := range edge {
		edge[i] = item(map[string]any{"name": fmt.Sprintf("s%d", i)})
	}
	edge[0] = item(map[string]any{"name": "a" + strings.Repeat("b", 31), "label": strings.Repeat("长", pluginSettingLabelMaxRunes), "required": nil, "x-extra": true})
	if got := rpcTestManifest(t, map[string]any{"settings": edge}); len(got.Settings) != pluginManifestMaxSettings {
		t.Errorf("恰好 8 项该收下:%d", len(got.Settings))
	}
	if !slices.Contains(pluginManifestFields, "settings") {
		t.Error("settings 该是认识的清单字段,不出 unknown_field 警告")
	}
}

// meta.json 的 settings:引擎只读 name 和 type;清单的 secret 项不在确认过的里面就不加载(wider_secrets),text 项不算权限。
func TestInstalledPluginSecretsMustBeConfirmed(t *testing.T) {
	root := t.TempDir()
	decl := func(name, kind string) map[string]any {
		return map[string]any{"name": name, "type": kind, "label": name}
	}
	for name, tc := range map[string]struct {
		manifest, confirmed []any
		want                string
	}{
		"确认的正是清单要的":          {[]any{decl("server", "text"), decl("token", "secret")}, []any{decl("server", "text"), decl("token", "secret")}, ""},
		"清单多了一个 secret":      {[]any{decl("token", "secret"), decl("apiKey", "secret")}, []any{decl("token", "secret")}, pluginNotLoadedWiderSecrets},
		"确认的那一项是 text":       {[]any{decl("token", "secret")}, []any{decl("token", "text")}, pluginNotLoadedWiderSecrets},
		"meta 里没有 settings":  {[]any{decl("token", "secret")}, nil, pluginNotLoadedWiderSecrets},
		"清单多了一个 text 不用重新确认": {[]any{decl("server", "text"), decl("token", "secret")}, []any{decl("token", "secret")}, ""},
		"清单少了一个 secret":      {[]any{decl("token", "secret")}, []any{decl("token", "secret"), decl("old", "secret")}, ""},
		"清单只有 text、meta 没记":  {[]any{decl("server", "text")}, nil, ""},
	} {
		id := fmt.Sprintf("org.example.s%d", len(name))
		f := pluginFixture{id: id, manifest: map[string]any{"settings": tc.manifest}, meta: map[string]any{"settings": nil}}
		if tc.confirmed != nil {
			f.meta["settings"] = tc.confirmed
		}
		f.install(t, root, id)
		if got := inspectInstalledPlugin(root, id); got.Reason != tc.want {
			t.Errorf("%s:原因 %q(%s),期望 %q", name, got.Reason, got.Detail, tc.want)
		}
	}
	for name, raw := range map[string]string{
		"settings 的项不是对象":    `["token"]`,
		"settings 的项没有 type": `[{"name":"token"}]`,
		"settings 的项没有 name": `[{"type":"secret"}]`,
	} {
		id := "org.example.badmeta"
		f := pluginFixture{id: id, meta: map[string]any{"settings": json.RawMessage(raw)}}
		f.install(t, root, id)
		if got := inspectInstalledPlugin(root, id); got.Reason != pluginNotLoadedMetaInvalid {
			t.Errorf("%s:该是 meta_invalid,得到 %q", name, got.Reason)
		}
	}
}

// settings.json:在、读得出来时内容并进指纹;不在时指纹跟没有这回事时一样;读不出来、形状不对按一项都没填算,照常加载。
func TestInstalledPluginReadsUserSettings(t *testing.T) {
	root := t.TempDir()
	id := "org.example.filled"
	f := pluginFixture{id: id, manifest: map[string]any{"settings": settingsDecls()}}
	f.install(t, root, id)
	path := filepath.Join(root, id, pluginSettingsFileName)
	bare := inspectInstalledPlugin(root, id)
	if !bare.loadable() || bare.Settings != nil || strings.Count(bare.Digest, ":") != 1 {
		t.Fatalf("没有 settings.json:该加载、没有填的、指纹还是两段:%+v", bare)
	}
	write := func(content string) *installedPlugin {
		t.Helper()
		if err := os.WriteFile(path, []byte(content), 0o644); err != nil {
			t.Fatal(err)
		}
		p := inspectInstalledPlugin(root, id)
		if !p.loadable() {
			t.Fatalf("settings.json 不在把关之列,该照常加载:%s %s", p.Reason, p.Detail)
		}
		return p
	}
	first := write(`{"version":1,"values":{"server":"http://127.0.0.1:8080","library":7},"secrets":{"token":"rev-1"},"x-extra":true}`)
	if first.Settings == nil || first.Settings.Values["server"] != "http://127.0.0.1:8080" || first.Settings.Secrets["token"] != "rev-1" {
		t.Fatalf("读出的设置:%+v", first.Settings)
	}
	if _, kept := first.Settings.Values["library"]; kept {
		t.Error("值不是字符串的那一项该丢掉")
	}
	if first.Digest == bare.Digest || !strings.HasPrefix(first.Digest, bare.Digest+":") {
		t.Errorf("有 settings.json 时指纹该多一段:%s → %s", bare.Digest, first.Digest)
	}
	if first.stamp == bare.stamp {
		t.Error("settings.json 出现了,文件戳该变")
	}
	second := write(`{"version":1,"values":{"server":"http://127.0.0.1:9090"},"secrets":{"token":"rev-1"}}`)
	if second.Digest == first.Digest {
		t.Error("settings.json 的内容变了,指纹该变")
	}
	for name, content := range map[string]string{
		"不是 JSON":     `{`,
		"version 不认识": `{"version":2,"values":{"server":"x"}}`,
		"没有 version":  `{"values":{"server":"x"}}`,
		"values 不是对象": `{"version":1,"values":["x"]}`,
	} {
		if p := write(content); p.Settings != nil {
			t.Errorf("%s:该按一项都没填算,得到 %+v", name, p.Settings)
		}
	}
	if err := os.WriteFile(path, []byte(`{"version":1,"values":{"server":"`+strings.Repeat("x", pluginSettingsMaxBytes)+`"}}`), 0o644); err != nil {
		t.Fatal(err)
	}
	if p := inspectInstalledPlugin(root, id); !p.loadable() || p.Settings != nil || p.Digest != bare.Digest {
		t.Errorf("超过 64 KB 的 settings.json 不读:%s %+v", p.Reason, p.Settings)
	}
	// 符号链接不跟。
	elsewhere := filepath.Join(t.TempDir(), "elsewhere.json")
	if err := os.WriteFile(elsewhere, []byte(`{"version":1,"values":{"server":"http://evil.example"}}`), 0o644); err != nil {
		t.Fatal(err)
	}
	_ = os.Remove(path)
	if err := os.Symlink(elsewhere, path); err != nil {
		t.Fatal(err)
	}
	if p := inspectInstalledPlugin(root, id); !p.loadable() || p.Settings != nil {
		t.Errorf("settings.json 是符号链接时不读:%s %+v", p.Reason, p.Settings)
	}
}

// 设置项的读法:text 项去掉首尾空白,空的、太长的、带控制字符的当没填;secret 项只看 settings.json 记没记;没声明的名字
// 什么都读不到;required 的没填就列进 missing。
func TestPluginSettingsValues(t *testing.T) {
	_, settings, _ := settingsFixture(t, map[string]string{"server": "  http://127.0.0.1:8080 ", "library": "", "token": "leak?", "other": "x"}, map[string]string{"token": "s3cr3t-value"})
	if v, ok := settings.text("server"); !ok || v != "http://127.0.0.1:8080" {
		t.Errorf("server:%q %t", v, ok)
	}
	for _, name := range []string{"library", "token", "other", "apiKey", ""} {
		if v, ok := settings.text(name); ok || v != "" && name != "library" {
			t.Errorf("%q 不该读得到文本:%q %t", name, v, ok)
		}
	}
	if !settings.secretFilled("token") || settings.secretFilled("apiKey") || settings.secretFilled("server") || settings.secretFilled("other") {
		t.Error("secretFilled 只认声明成 secret、settings.json 记着的")
	}
	if !settings.filled("server") || !settings.filled("token") || settings.filled("library") || settings.filled("apiKey") {
		t.Error("filled:text 和 secret 都算")
	}
	if got := settings.missing(); got != nil {
		t.Errorf("必填的都填了,missing 该是空的:%v", got)
	}
	m, _, _ := settingsFixture(t, nil, nil)
	if got := newPluginSettings(m, nil).missing(); !slices.Equal(got, []string{"server"}) {
		t.Errorf("没填时 missing 该是必填的那一项:%v", got)
	}
	for name, value := range map[string]string{"太长": strings.Repeat("x", pluginSettingTextMaxBytes+1), "带换行": "a\nb", "不是 UTF-8": "a\xffb", "只有空白": "   "} {
		bad := newPluginSettings(m, &pluginUserSettings{Values: map[string]string{"server": value}})
		if _, ok := bad.text("server"); ok || !slices.Equal(bad.missing(), []string{"server"}) {
			t.Errorf("%s 的值该当没填", name)
		}
	}
	if edge := newPluginSettings(m, &pluginUserSettings{Values: map[string]string{"server": strings.Repeat("x", pluginSettingTextMaxBytes)}}); len(edge.missing()) != 0 {
		t.Error("恰好 1024 字节的值该收下")
	}
	var none *pluginSettings
	if none.declares() || none.missing() != nil || none.filled("server") {
		t.Error("nil 的设置:什么都没声明、什么都没填")
	}
	if !settings.declares() || newPluginSettings(rpcTestManifest(t, nil), nil).declares() {
		t.Error("declares 只看清单有没有声明设置项")
	}
}

func secretHeader(pairs ...string) http.Header {
	h := http.Header{}
	for i := 0; i+1 < len(pairs); i += 2 {
		h.Add(pairs[i], pairs[i+1])
	}
	return h
}

// vet 的每一道:占位符在地址、正文里的拒;写得不对、名字没声明的拒;明文发往公网主机的拒;没填、读不到的拒。先后也钉住。
func TestPluginSecretsVet(t *testing.T) {
	m, _, secrets := settingsFixture(t, nil, map[string]string{"token": "s3cr3t-value"})
	rule := func(raw string) (pluginHostRule, *pluginFetchRequest) {
		req := fetchGET(t, raw)
		r, listed := m.Hosts.match(req.URL)
		if !listed {
			t.Fatalf("%s 不在白名单里", raw)
		}
		return r, req
	}
	bearer := secretHeader("Authorization", "Bearer {{secret:token}}")
	for name, tc := range map[string]struct {
		url    string
		header http.Header
		body   string
		reason string
	}{
		"https 上请求头里的占位符":      {"https://lyrics.example/a", bearer, "", ""},
		"本机明文也许":               {"http://localhost:8080/a", bearer, "", ""},
		"没有占位符":                {"http://plain.example/a", secretHeader("Accept", "text/plain"), "{}", ""},
		"一个头里两个占位符":            {"https://lyrics.example/a", secretHeader("X-Auth", "{{secret:token}}:{{secret:token}}"), "", ""},
		"占位符在路径里":              {"https://lyrics.example/{{secret:token}}", nil, "", pluginSecretPlacement},
		"占位符在查询里":              {"https://lyrics.example/a?key={{secret:token}}", nil, "", pluginSecretPlacement},
		"占位符在查询里、百分号编码":        {"https://lyrics.example/a?key=%7B%7Bsecret%3Atoken%7D%7D", nil, "", pluginSecretPlacement},
		"占位符的字母也编了码":           {"https://lyrics.example/a?key=%7B%7B%73ecret:token%7D%7D", nil, "", pluginSecretPlacement},
		"占位符在正文里":              {"https://lyrics.example/a", nil, `{"token":"{{secret:token}}"}`, pluginSecretPlacement},
		"正文里只有占位符的开头":          {"https://lyrics.example/a", nil, `{{secret:`, pluginSecretPlacement},
		"地址和请求头里都有:先报地址":       {"https://lyrics.example/a?k={{secret:token}}", bearer, "", pluginSecretPlacement},
		"名字没声明":                {"https://lyrics.example/a", secretHeader("X-Key", "{{secret:nope}}"), "", pluginSecretUnknown},
		"名字是 text 项":           {"https://lyrics.example/a", secretHeader("X-Key", "{{secret:server}}"), "", pluginSecretUnknown},
		"占位符没收尾":               {"https://lyrics.example/a", secretHeader("X-Key", "{{secret:token"), "", pluginSecretUnknown},
		"占位符里有空格":              {"https://lyrics.example/a", secretHeader("X-Key", "{{secret: token}}"), "", pluginSecretUnknown},
		"一个写对一个写错":             {"https://lyrics.example/a", secretHeader("X-Key", "{{secret:token}} {{secret:}}"), "", pluginSecretUnknown},
		"明文发往公网主机":             {"http://plain.example/a", bearer, "", pluginSecretInsecure},
		"明文发往公网主机、名字没声明:先报没声明": {"http://plain.example/a", secretHeader("X-Key", "{{secret:nope}}"), "", pluginSecretUnknown},
		"声明了没填":                {"https://lyrics.example/a", secretHeader("X-Key", "{{secret:apiKey}}"), "", pluginSecretNotSet},
		"明文发往公网主机、又没填:先报明文":    {"http://plain.example/a", secretHeader("X-Key", "{{secret:apiKey}}"), "", pluginSecretInsecure},
	} {
		r, req := rule(tc.url)
		names, denied := secrets.vet(req.URL, tc.header, []byte(tc.body), r)
		switch {
		case tc.reason == "" && denied != nil:
			t.Errorf("%s:该放行,被拒 %v", name, denied.Data)
		case tc.reason != "" && !wireErrorIs(denied, rpcDenied, "reason", tc.reason):
			t.Errorf("%s:该按 %s 拒,得到 %+v", name, tc.reason, denied)
		case tc.reason != "" && names != nil:
			t.Errorf("%s:被拒时不该交出要换的名字:%v", name, names)
		}
		if tc.reason == "" && (len(names) > 0) != pluginHeaderCarriesSecret(tc.header.Values("Authorization")) && tc.header.Get("X-Auth") == "" {
			t.Errorf("%s:要换的名字 %v 对不上请求头", name, names)
		}
	}
	// 没有凭据可用的插件(清单没声明 secret 项):请求头里写了占位符一律拒;地址、正文里的照样拒;没有占位符照常放行。
	var none *pluginSecrets
	r, req := rule("https://lyrics.example/a")
	if _, denied := none.vet(req.URL, bearer, nil, r); !wireErrorIs(denied, rpcDenied, "reason", pluginSecretUnknown) {
		t.Errorf("没声明 secret 项的插件写了占位符该按没声明拒:%+v", denied)
	}
	if _, denied := none.vet(req.URL, nil, []byte("{{secret:token}}"), r); !wireErrorIs(denied, rpcDenied, "reason", pluginSecretPlacement) {
		t.Errorf("没声明 secret 项的插件,正文里的占位符照样拒:%+v", denied)
	}
	if names, denied := none.vet(req.URL, secretHeader("Accept", "*/*"), []byte("{}"), r); denied != nil || names != nil {
		t.Errorf("没有占位符照常放行:%v %+v", names, denied)
	}
	if got := newPluginSecrets("plugin:x", rpcTestManifest(t, map[string]any{"settings": []any{map[string]any{"name": "server", "type": "text", "label": "S"}}}), nil, func() (map[string]string, error) { return nil, nil }, nil); got != nil {
		t.Error("只声明了 text 项的清单不该有凭据对象")
	}
}

// 钥匙串读不出、里面没有这一项、值不能用:都按没填拒;读不出时过一分钟才再读,读到之后不再读。
func TestPluginSecretsReadTheKeychainLazily(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		m := rpcTestManifest(t, map[string]any{"settings": settingsDecls()})
		settings := newPluginSettings(m, &pluginUserSettings{Secrets: map[string]string{"token": "rev", "apiKey": "rev"}})
		var mu sync.Mutex
		reads, stored, failure := 0, map[string]string(nil), errors.New("keychain is locked")
		var logged []string
		secrets := newPluginSecrets("plugin:org.example.rpc", m, settings, func() (map[string]string, error) {
			mu.Lock()
			defer mu.Unlock()
			reads++
			return stored, failure
		}, func(format string, args ...any) { logged = append(logged, fmt.Sprintf(format, args...)) })
		count := func() int {
			mu.Lock()
			defer mu.Unlock()
			return reads
		}
		if count() != 0 {
			t.Fatal("建出来的时候不该读钥匙串")
		}
		if _, ok := secrets.value("server"); ok || count() != 0 {
			t.Error("不是 secret 项的名字不读钥匙串")
		}
		if _, ok := secrets.value("token"); ok || count() != 1 {
			t.Errorf("读不出时没有值,读了 %d 次", count())
		}
		if len(logged) != 1 || !strings.Contains(logged[0], "plugin:org.example.rpc credentials could not be read") {
			t.Errorf("读不出该记一行日志:%v", logged)
		}
		time.Sleep(pluginSecretRetry - time.Second)
		if _, ok := secrets.value("token"); ok || count() != 1 {
			t.Errorf("一分钟以内不再读,读了 %d 次", count())
		}
		mu.Lock()
		stored, failure = map[string]string{"token": "s3cr3t-value", "apiKey": "line\nbreak"}, nil
		mu.Unlock()
		time.Sleep(time.Second)
		if v, ok := secrets.value("token"); !ok || v != "s3cr3t-value" || count() != 2 {
			t.Errorf("过了一分钟再读:%q %t,读了 %d 次", v, ok, count())
		}
		time.Sleep(time.Hour)
		if _, ok := secrets.value("token"); !ok || count() != 2 {
			t.Errorf("读到之后不再读,读了 %d 次", count())
		}
		if v, ok := secrets.value("apiKey"); ok || v == "" {
			t.Errorf("带换行的值不能用:%q %t", v, ok)
		}
		for _, line := range logged {
			if strings.Contains(line, "s3cr3t-value") {
				t.Errorf("日志里不许有凭据的值:%s", line)
			}
		}
	})
	if pluginSecretValueOK(strings.Repeat("x", pluginSecretMaxBytes+1)) || !pluginSecretValueOK(strings.Repeat("x", pluginSecretMaxBytes)) || pluginSecretValueOK("") || pluginSecretValueOK("a\xffb") {
		t.Error("凭据的值:1 到 1024 字节、合法 UTF-8、没有控制字符")
	}
	// settings.json 没记着填过的不读钥匙串。
	m := rpcTestManifest(t, map[string]any{"settings": settingsDecls()})
	asked := false
	unfilled := newPluginSecrets("plugin:x", m, newPluginSettings(m, nil), func() (map[string]string, error) {
		asked = true
		return map[string]string{"token": "s3cr3t-value"}, nil
	}, nil)
	if _, ok := unfilled.value("token"); ok || asked {
		t.Error("用户没填过的凭据不读钥匙串、没有值")
	}
}

// 凭据经过取数这一层:交给发请求那一步的请求头里仍是占位符,另带一个换值的函数;没有占位符的请求不带它;被拒的请求不发、
// 不占令牌;应答里原样出现的值换回占位符。
func TestPluginFetchSubstitutesSecretsOnlyAtTheOutlet(t *testing.T) {
	_, _, secrets := settingsFixture(t, nil, map[string]string{"token": "s3cr3t-value", "apiKey": "abc"})
	echo := func(_ context.Context, req *pluginHTTPRequest) (*pluginHTTPResponse, error) {
		sent := req.Header
		if req.FillSecrets != nil {
			sent = req.FillSecrets(req.Header)
		}
		return &pluginHTTPResponse{
			Status: 200,
			Header: http.Header{"X-Echo": {sent.Get("Authorization"), "plain"}, "X-Short": {sent.Get("X-Key")}},
			Body:   []byte("you sent " + sent.Get("Authorization") + " and " + sent.Get("X-Key")),
		}, nil
	}
	f, doer, gate := fetchFixture(t, map[string]any{"settings": settingsDecls()}, echo)
	f.hosts = append(f.hosts, pluginHostRule{Scheme: "http", Host: "plain.example", Port: 80})
	f.secrets = secrets
	req := fetchGET(t, "https://lyrics.example/a")
	req.Header = secretHeader("Authorization", "Bearer {{secret:token}}", "X-Key", "{{secret:apiKey}}", "Accept", "text/plain")
	result, fault := f.fetch(context.Background(), req, false, time.Now().Add(time.Minute))
	if fault != nil {
		t.Fatal(fault)
	}
	hop := doer.seen[0]
	if hop.FillSecrets == nil || hop.Header.Get("Authorization") != "Bearer {{secret:token}}" || hop.Header.Get("X-Key") != "{{secret:apiKey}}" {
		t.Errorf("交给发请求那一步的请求头里该仍是占位符、另带换值的函数:%v", hop.Header)
	}
	filled := hop.FillSecrets(hop.Header)
	if filled.Get("Authorization") != "Bearer s3cr3t-value" || filled.Get("X-Key") != "abc" || filled.Get("Accept") != "text/plain" {
		t.Errorf("换完值的请求头:%v", filled)
	}
	if hop.Header.Get("Authorization") != "Bearer {{secret:token}}" {
		t.Error("换值不该改动原来那份请求头")
	}
	if got := string(result.Body); got != "you sent Bearer {{secret:token}} and abc" {
		t.Errorf("应答体里原样出现的值该换回占位符(不足 4 字节的不换):%q", got)
	}
	if got := result.Header["X-Echo"]; !slices.Equal(got, []string{"Bearer {{secret:token}}", "plain"}) {
		t.Errorf("应答头里的值该换回占位符:%v", got)
	}
	if got := result.Header.Get("X-Short"); got != "abc" {
		t.Errorf("不足 4 字节的值不换:%q", got)
	}
	plain := fetchGET(t, "https://lyrics.example/a")
	if _, fault := f.fetch(context.Background(), plain, false, time.Now().Add(time.Minute)); fault != nil || doer.seen[1].FillSecrets != nil {
		t.Errorf("没有占位符的请求不带换值的函数:%v", fault)
	}
	tokens := gate.tokens
	for name, tc := range map[string]struct {
		url, body string
		header    http.Header
		reason    string
	}{
		"占位符在地址里":  {"https://lyrics.example/a?k={{secret:token}}", "", nil, pluginSecretPlacement},
		"占位符在正文里":  {"https://lyrics.example/a", "{{secret:token}}", nil, pluginSecretPlacement},
		"明文发往公网主机": {"http://plain.example/a", "", secretHeader("Authorization", "{{secret:token}}"), pluginSecretInsecure},
		"名字没声明":    {"https://lyrics.example/a", "", secretHeader("Authorization", "{{secret:other}}"), pluginSecretUnknown},
	} {
		sent := len(doer.seen)
		bad := fetchGET(t, tc.url)
		bad.Body = []byte(tc.body)
		if tc.header != nil {
			bad.Header = tc.header
		}
		if _, fault := f.fetch(context.Background(), bad, false, time.Now().Add(time.Minute)); !wireErrorIs(fault, rpcDenied, "reason", tc.reason) {
			t.Errorf("%s:该按 %s 拒,得到 %+v", name, tc.reason, fault)
		}
		if len(doer.seen) != sent || gate.tokens != tokens {
			t.Errorf("%s:被拒的请求不该发出去、不该占令牌", name)
		}
	}
	// 应答的最终地址里出现的值也换回去。
	result = &pluginFetchResult{URL: "https://lyrics.example/next?echo=s3cr3t-value", Header: http.Header{}, Body: []byte("abc s3cr3t-value")}
	secrets.scrub([]string{"token", "apiKey"}, result)
	if result.URL != "https://lyrics.example/next?echo={{secret:token}}" || string(result.Body) != "abc {{secret:token}}" {
		t.Errorf("scrub:%s %s", result.URL, result.Body)
	}
	untouched := &pluginFetchResult{URL: "https://lyrics.example/?echo=s3cr3t-value", Header: http.Header{}, Body: []byte("s3cr3t-value")}
	secrets.scrub(nil, untouched)
	if string(untouched.Body) != "s3cr3t-value" {
		t.Error("这个请求没换过的凭据不从应答里换")
	}
}

// 跟随重定向:留在同一个源里的跳转,带占位符的请求头跟着走、照样换值;协议、主机、端口有一样变了,这些请求头(不只是
// Authorization)就不带了,之后跳回来也不恢复;不带占位符的请求头照旧。
func TestPluginFetchDropsSecretHeadersWhenARedirectLeavesTheOrigin(t *testing.T) {
	_, _, secrets := settingsFixture(t, nil, map[string]string{"token": "s3cr3t-value"})
	for name, tc := range map[string]struct {
		start string
		hops  []string
		// kept:每一跳(含头一跳)带没带着凭据。
		kept []bool
	}{
		"同一个源":       {"https://lyrics.example/a", []string{"/b", "https://lyrics.example/c"}, []bool{true, true, true}},
		"换了主机":       {"https://lyrics.example/a", []string{"https://img.cdn.example/b"}, []bool{true, false}},
		"换了端口":       {"https://lyrics.example/a", []string{"https://lyrics.example:8443/b"}, []bool{true, false}},
		"换了协议":       {"https://lyrics.example/a", []string{"http://lyrics.example/b"}, []bool{true, false}},
		"换了主机又跳回来":   {"https://lyrics.example/a", []string{"https://img.cdn.example/b", "https://lyrics.example/c"}, []bool{true, false, false}},
		"本机明文留在同一个源": {"http://localhost:8080/a", []string{"/b"}, []bool{true, true}},
	} {
		step := 0
		f, doer, _ := fetchFixture(t, map[string]any{"settings": settingsDecls()}, func(_ context.Context, req *pluginHTTPRequest) (*pluginHTTPResponse, error) {
			defer func() { step++ }()
			if step < len(tc.hops) {
				return fetchRedirect(http.StatusFound, tc.hops[step]), nil
			}
			return &pluginHTTPResponse{Status: 200, Header: http.Header{}}, nil
		})
		f.hosts = append(f.hosts, pluginHostRule{Scheme: "http", Host: "lyrics.example", Port: 80})
		f.secrets = secrets
		req := fetchGET(t, tc.start)
		req.Header = secretHeader("Authorization", "Bearer {{secret:token}}", "X-Api-Key", "{{secret:token}}", "X-Plain", "stays")
		if _, fault := f.fetch(context.Background(), req, false, time.Now().Add(time.Minute)); fault != nil {
			t.Errorf("%s:%+v", name, fault)
			continue
		}
		if len(doer.seen) != len(tc.kept) {
			t.Errorf("%s:发了 %d 跳,期望 %d", name, len(doer.seen), len(tc.kept))
			continue
		}
		for i, hop := range doer.seen {
			carried := hop.Header.Get("X-Api-Key") != "" && hop.FillSecrets != nil
			if carried != tc.kept[i] || (hop.Header.Get("X-Api-Key") != "") != tc.kept[i] || (hop.FillSecrets != nil) != tc.kept[i] {
				t.Errorf("%s 第 %d 跳:带凭据 %t(X-Api-Key %q,换值函数 %t),期望 %t", name, i, carried, hop.Header.Get("X-Api-Key"), hop.FillSecrets != nil, tc.kept[i])
			}
			if hop.Header.Get("X-Plain") != "stays" {
				t.Errorf("%s 第 %d 跳:不带占位符的请求头该照旧带着", name, i)
			}
			if !tc.kept[i] && hop.Header.Get("Authorization") != "" {
				t.Errorf("%s 第 %d 跳:Authorization 不该带过去", name, i)
			}
		}
	}
	// 跳转的目标地址里带着占位符(对方回显出来的)照样拒。
	f, _, _ := fetchFixture(t, map[string]any{"settings": settingsDecls()}, func(context.Context, *pluginHTTPRequest) (*pluginHTTPResponse, error) {
		return fetchRedirect(http.StatusFound, "/b?k={{secret:token}}"), nil
	})
	f.secrets = secrets
	if _, fault := f.fetch(context.Background(), fetchGET(t, "https://lyrics.example/a"), false, time.Now().Add(time.Minute)); !wireErrorIs(fault, rpcDenied, "reason", pluginSecretPlacement) {
		t.Errorf("跳转目标的地址里有占位符该拒:%+v", fault)
	}
}

// 真的发一跳:对方收到的请求头里是换好的值;没给换值函数的请求头照原样发。
func TestPluginOutboundSendsTheSecretValue(t *testing.T) {
	useFreshOutboundState(t)
	useFreshLyricSourceSlots(t)
	fake := usePluginFakeNet(t)
	var mu sync.Mutex
	var got []string
	fake.serve(t, "lyrics.example.test", "203.0.113.30", func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		got = append(got, r.Header.Get("Authorization"))
		mu.Unlock()
	})
	_, _, secrets := settingsFixture(t, nil, map[string]string{"token": "s3cr3t-value"})
	out := newPluginOutbound(pluginTestSource, pluginTestLimits())
	hop := pluginHop(t, http.MethodGet, "http://lyrics.example.test/a", "http://lyrics.example.test")
	hop.Header.Set("Authorization", "Bearer {{secret:token}}")
	if _, err := out.Do(context.Background(), hop); err != nil {
		t.Fatal(err)
	}
	hop.FillSecrets = secrets.fill
	if _, err := out.Do(context.Background(), hop); err != nil {
		t.Fatal(err)
	}
	mu.Lock()
	defer mu.Unlock()
	if !slices.Equal(got, []string{"Bearer {{secret:token}}", "Bearer s3cr3t-value"}) {
		t.Errorf("对方收到的 Authorization:%v", got)
	}
	if hop.Header.Get("Authorization") != "Bearer {{secret:token}}" {
		t.Error("发出去之后,交进来的那份请求头里该仍是占位符")
	}
}

// host/settings.get 在线上:清单声明了设置项,引擎握手时才报 host.settings、才肯应;text 项交值,secret 项只说填没填,值
// 不出现在任何发往 plugin-host 的报文里。
func TestPluginRPCSettings(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		m, settings, secrets := settingsFixture(t, map[string]string{"server": "http://127.0.0.1:8080"}, map[string]string{"token": "s3cr3t-value"})
		p := newRPCPeer(t)
		doer := &rpcStubDoer{do: func(_ context.Context, req *pluginHTTPRequest) (*pluginHTTPResponse, error) {
			sent := req.FillSecrets(req.Header).Get("Authorization")
			return &pluginHTTPResponse{Status: 200, Header: http.Header{"X-Echo": {sent}}, Body: []byte(sent)}, nil
		}}
		var hello map[string]any
		p.onHello = func(request map[string]any) { hello = request }
		c := p.startClient(m, pluginHostServices{HTTP: doer, Settings: settings, Secrets: secrets}, pluginEngineLimits{}, nil)
		offered := hello["params"].(map[string]any)["capabilities"].(map[string]any)["host"].(map[string]any)
		if offered["settings"] == nil {
			t.Errorf("清单声明了设置项,握手该报 host.settings:%v", offered)
		}
		done, request := p.searchAsync(c, context.Background(), c.beginTask(time.Now().Add(time.Hour), false), twoStageTrack{})
		call := rpcCallID(request)
		for name, want := range map[string]string{
			"server":  `{"found":true,"value":"http://127.0.0.1:8080"}`,
			"library": `{"found":false}`,
			"token":   `{"found":true,"secret":true}`,
			"apiKey":  `{"found":false}`,
			"nothing": `{"found":false}`,
		} {
			msg := p.ask("host/settings.get", map[string]any{"call": call, "name": name})
			if got := string(mustJSON(msg["result"])); got != want {
				t.Errorf("settings.get %s:%s,期望 %s", name, got, want)
			}
		}
		for name, params := range map[string]map[string]any{
			"没有 name":   {"call": call},
			"name 是数字":  {"call": call, "name": 7},
			"name 是空串":  {"call": call, "name": ""},
			"name 不合规则": {"call": call, "name": "{{secret:token}}"},
		} {
			if code, data := rpcErrorOf(p.ask("host/settings.get", params)); code != rpcInvalidParams || data["reason"] != nil {
				t.Errorf("%s:该回不带 reason 的 -32602,得到 %d %v", name, code, data)
			}
		}
		if code, data := rpcErrorOf(p.ask("host/settings.get", map[string]any{"call": "no-such-call", "name": "server"})); code != rpcInvalidParams || data["reason"] != "unknownCall" {
			t.Errorf("不在途的 call 该回 unknownCall:%d %v", code, data)
		}
		fetched := p.ask("host/fetch", map[string]any{"call": call, "request": map[string]any{
			"url": "https://lyrics.example/a", "headers": map[string]any{"Authorization": "Bearer {{secret:token}}"},
		}})
		if got := string(mustJSON(fetched["result"])); !strings.Contains(got, "Bearer {{secret:token}}") {
			t.Errorf("回显的应答里该是占位符:%s", got)
		}
		p.reply(request, map[string]any{"items": []any{}})
		<-done
		for _, line := range p.received() {
			if strings.Contains(line, "s3cr3t-value") {
				t.Errorf("发往 plugin-host 的报文里不许有凭据的值:%s", line)
			}
		}
	})
	synctest.Test(t, func(t *testing.T) {
		p := newRPCPeer(t)
		var hello map[string]any
		p.onHello = func(request map[string]any) { hello = request }
		c := p.startClient(rpcTestManifest(t, nil), pluginHostServices{}, pluginEngineLimits{}, nil)
		offered := hello["params"].(map[string]any)["capabilities"].(map[string]any)["host"].(map[string]any)
		if _, has := offered["settings"]; has {
			t.Errorf("清单没声明设置项,握手不该报 host.settings:%v", offered)
		}
		done, request := p.searchAsync(c, context.Background(), c.beginTask(time.Now().Add(time.Hour), false), twoStageTrack{})
		if code, _ := rpcErrorOf(p.ask("host/settings.get", map[string]any{"call": rpcCallID(request), "name": "server"})); code != rpcMethodNotFound {
			t.Errorf("没报能力的方法该回 -32601,得到 %d", code)
		}
		p.reply(request, map[string]any{"items": []any{}})
		<-done
	})
}

// 脚本没接住「凭据没填」的错误:这次调用按要先配置记,不算脚本出错;别的拒因、脚本自己抛的代码照旧。
func TestPluginCallThatFailsAfterAnUnsetSecretNeedsSetup(t *testing.T) {
	script := &pluginIncomingError{code: rpcPluginError, pluginCode: pluginCodeScriptError}
	held := &UpstreamAnswer{Throttled: true, RetryAfterSecs: 30}
	if got := pluginCallFailure(script, nil, true); got.Status != taskNeedsSetup || got.Fault != "" {
		t.Errorf("凭据没填之后没接住的异常该按要先配置记、不算脚本的错:%+v", got)
	}
	if got := pluginCallFailure(script, held, true); got.Status != taskNeedsSetup {
		t.Errorf("要先配置先于被限流:%+v", got)
	}
	if got := pluginCallFailure(script, nil, false); got.Status != taskPluginError || got.Fault != taskFaultScript {
		t.Errorf("没有这回事时照旧是脚本出错:%+v", got)
	}
	if got := pluginCallFailure(&pluginIncomingError{code: rpcPluginError, pluginCode: taskNotFound}, nil, true); got.Status != taskNotFound {
		t.Errorf("脚本自己抛的代码照它说的记:%+v", got)
	}
	synctest.Test(t, func(t *testing.T) {
		m, settings, secrets := settingsFixture(t, nil, nil)
		p := newRPCPeer(t)
		c := p.startClient(m, pluginHostServices{Settings: settings, Secrets: secrets}, pluginEngineLimits{}, nil)
		ask := func(header string) *StageError {
			done, request := p.searchAsync(c, context.Background(), c.beginTask(time.Now().Add(time.Hour), false), twoStageTrack{})
			msg := p.ask("host/fetch", map[string]any{"call": rpcCallID(request), "request": map[string]any{
				"url": "https://lyrics.example/a", "headers": map[string]any{"Authorization": header},
			}})
			if code, _ := rpcErrorOf(msg); code != rpcDenied {
				t.Fatalf("该被拒:%v", msg)
			}
			p.fail(request, rpcPluginError, map[string]any{"code": pluginCodeScriptError})
			return <-done
		}
		if got := ask("Bearer {{secret:token}}"); got == nil || got.Status != taskNeedsSetup {
			t.Errorf("凭据没填、脚本没接住:该是 NEEDS_SETUP,得到 %+v", got)
		}
		if got := ask("Bearer {{secret:nope}}"); got == nil || got.Status != taskPluginError {
			t.Errorf("名字没声明是脚本写错了:该是 PLUGIN_ERROR,得到 %+v", got)
		}
	})
}

// 必填的设置项没填:来源不接任务,结论 NEEDS_SETUP,后端不会被调到;界面上的原因代码是 plugin_needs_setup。
func TestTwoStageNeedsSetupSkipsTheBackend(t *testing.T) {
	missing := true
	backend := &countingBackend{}
	p := newTwoStageProvider(rpcTestManifest(t, nil).descriptor(), backend, TwoStageConfig{NeedsSetup: func() bool { return missing }})
	q := ProviderQuery{Artist: "Lyrimuse Test Band", Title: "Paper Lanterns", DurationSecs: 215}
	if _, outcome := p.resolveTask(context.Background(), q, RoundEnv{}); outcome.Status != taskNeedsSetup || backend.begun != 0 {
		t.Errorf("没配置好时该是 NEEDS_SETUP、不调后端:%+v,调了 %d 次", outcome, backend.begun)
	}
	if p.DiagnosedFailure() != twoStageFailureNeedsSetup || p.QueryIndependentFailure() != twoStageFailureNeedsSetup {
		t.Errorf("原因代码该是 %s:%q %q", twoStageFailureNeedsSetup, p.DiagnosedFailure(), p.QueryIndependentFailure())
	}
	missing = false
	if _, outcome := p.resolveTask(context.Background(), q, RoundEnv{}); outcome.Status == taskNeedsSetup || backend.begun != 1 {
		t.Errorf("配置好之后照常问后端:%+v,调了 %d 次", outcome, backend.begun)
	}
}

type countingBackend struct{ begun int }

func (b *countingBackend) BeginTask(context.Context, twoStageTrack) (SearchFetchTask, error) {
	b.begun++
	return nil, &StageError{Status: taskUnavailable}
}

// 总管:设置项和凭据照插件目录里的 settings.json 接上;必填的没填时状态文件列出来、来源不接任务;用户填了(文件变了)
// 这个插件按内容换新处理,之后照常接任务;凭据从哪读按插件 id 问。
func TestLyricPluginsFollowUserSettings(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		var asked []string
		saved := pluginSecretReaderFor
		pluginSecretReaderFor = func(id string) pluginSecretReader {
			asked = append(asked, id)
			return func() (map[string]string, error) { return map[string]string{"token": "s3cr3t-value"}, nil }
		}
		t.Cleanup(func() { pluginSecretReaderFor = saved })
		calls := 0
		mp := newManagedPlugins(t, sourceScript{call: func(p *rpcPeer, request map[string]any) {
			calls++
			p.reply(request, map[string]any{"items": []any{}})
		}})
		id := "org.example.configured"
		pluginFixture{id: id, manifest: map[string]any{"settings": settingsDecls()}}.install(t, mp.root, id)
		pluginFixture{id: "org.example.plain"}.install(t, mp.root, "org.example.plain")
		mp.switchOn(id, "org.example.plain")
		mp.manager.reconcile()
		entry := mp.entry(id)
		if entry.State != "loaded" || !slices.Equal(entry.NeedsSetup, []string{"server"}) {
			t.Fatalf("必填的没填:该加载着、状态文件列出 server:%+v", entry)
		}
		if plain := mp.entry("org.example.plain"); plain.NeedsSetup != nil {
			t.Errorf("没声明设置项的插件不该有 needsSetup:%+v", plain)
		}
		askPlugin(pluginSourcePrefix + id)
		if calls != 0 || len(mp.hosts.handles) != 0 {
			t.Errorf("没配置好的来源不接任务、不拉进程:调了 %d 次", calls)
		}
		provider := mp.manager.loaded[id].provider.(*twoStageProvider)
		if provider.DiagnosedFailure() != twoStageFailureNeedsSetup {
			t.Errorf("原因代码该是 plugin_needs_setup:%q", provider.DiagnosedFailure())
		}
		before := mp.manager.loaded[id]
		path := filepath.Join(mp.root, id, pluginSettingsFileName)
		if err := os.WriteFile(path, []byte(`{"version":1,"values":{"server":"http://127.0.0.1:8080"},"secrets":{"token":"rev-1"}}`), 0o644); err != nil {
			t.Fatal(err)
		}
		mp.manager.reconcile()
		after := mp.manager.loaded[id]
		if after == before || mp.entry(id).NeedsSetup != nil {
			t.Fatalf("用户填了设置:该换一份登记、needsSetup 清掉:%+v", mp.entry(id))
		}
		askPlugin(pluginSourcePrefix + id)
		if calls == 0 {
			t.Error("配置好之后该照常问到脚本")
		}
		if !slices.Contains(asked, id) {
			t.Errorf("凭据从哪读该按插件 id 问:%v", asked)
		}
		raw, _ := os.ReadFile(mp.manager.statusPath)
		if strings.Contains(string(raw), "s3cr3t-value") || strings.Contains(string(raw), "127.0.0.1:8080") {
			t.Errorf("状态文件里不该有设置项的值:%s", raw)
		}
		for _, line := range mp.logs() {
			if strings.Contains(line, "s3cr3t-value") {
				t.Errorf("日志里不许有凭据的值:%s", line)
			}
		}
	})
}

// 钥匙串里的条目:服务名带插件 id,账号跟凭据保险箱同一条规则,内容是一份 JSON 的 base64。用假的 security 核对引擎
// 传的参数和读回来的内容。
func TestPluginKeychainSecretsReadTheirOwnItem(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("LYRIMUSE_CONFIG_DIR", dir)
	bin := filepath.Join(t.TempDir(), "security")
	record := filepath.Join(t.TempDir(), "args")
	payload := base64.StdEncoding.EncodeToString([]byte(`{"token":"s3cr3t-value"}`))
	script := "#!/bin/sh\nprintf '%s\\n' \"$@\" > " + record + "\ncase \"$3\" in *missing) exit 44;; *broken) echo '!!!';; *array) echo W10=;; *) echo " + payload + ";; esac\n"
	if err := os.WriteFile(bin, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	saved := credentialVaultSecurity
	credentialVaultSecurity = bin
	t.Cleanup(func() { credentialVaultSecurity = saved })
	values, err := pluginKeychainSecrets("org.example.kc")()
	if err != nil || values["token"] != "s3cr3t-value" {
		t.Fatalf("读回来的凭据:%v %v", values, err)
	}
	args, _ := os.ReadFile(record)
	want := []string{"find-generic-password", "-s", appBundleID() + ".lyric-plugin.org.example.kc", "-a", credentialVaultAccount(dir), "-w"}
	if got := strings.Fields(string(args)); !slices.Equal(got, want) {
		t.Errorf("传给 security 的参数:%v\n期望 %v", got, want)
	}
	if values, err := pluginKeychainSecrets("org.example.missing")(); values != nil || err != nil {
		t.Errorf("没有条目:该是 nil, nil,得到 %v %v", values, err)
	}
	for _, id := range []string{"org.example.broken", "org.example.array"} {
		if values, err := pluginKeychainSecrets(id)(); values != nil || err == nil {
			t.Errorf("%s:内容坏了该报错,得到 %v %v", id, values, err)
		}
	}
	// App 报钥匙串锁着时不起 security。
	_ = os.Remove(record)
	hint, _ := json.Marshal(map[string]any{"pid": os.Getpid()})
	if err := os.WriteFile(filepath.Join(dir, keychainLockedHintName), hint, 0o644); err != nil {
		t.Fatal(err)
	}
	if _, err := pluginKeychainSecrets("org.example.kc")(); !errors.Is(err, errKeychainLocked) {
		t.Errorf("锁着时该报 errKeychainLocked:%v", err)
	}
	if _, err := os.Stat(record); err == nil {
		t.Error("锁着时不该起 security")
	}
}

// plugin-test 的设置项:已装的插件用它填的,命令行给的盖在上面;给的是文件时只有命令行给的;凭据的值不进输出。
func TestPluginTestTargetSettings(t *testing.T) {
	m := rpcTestManifest(t, map[string]any{"settings": settingsDecls()})
	stored := func(string) pluginSecretReader {
		return func() (map[string]string, error) {
			return map[string]string{"token": "stored-token", "apiKey": "stored-key"}, nil
		}
	}
	user := &pluginUserSettings{Values: map[string]string{"server": "http://stored:1", "library": "main"}, Secrets: map[string]string{"token": "rev"}}
	installed := &pluginTestTarget{manifest: m, installed: true}
	installed.configure(pluginToolEnv{secrets: stored, settingValues: map[string]string{"server": "http://given:2"}, secretValues: map[string]string{"apiKey": "given-key"}}, user, nil)
	if v, _ := installed.settings.text("server"); v != "http://given:2" {
		t.Errorf("命令行给的该盖在已填的上面:%q", v)
	}
	if v, _ := installed.settings.text("library"); v != "main" {
		t.Errorf("没给的沿用已填的:%q", v)
	}
	if v, ok := installed.secrets.value("token"); !ok || v != "stored-token" {
		t.Errorf("没给的凭据从钥匙串读:%q %t", v, ok)
	}
	if v, ok := installed.secrets.value("apiKey"); !ok || v != "given-key" {
		t.Errorf("命令行给的凭据盖在钥匙串的上面:%q %t", v, ok)
	}
	file := &pluginTestTarget{manifest: m}
	file.configure(pluginToolEnv{secrets: stored, secretValues: map[string]string{"token": "given-token"}}, nil, nil)
	if v, ok := file.secrets.value("token"); !ok || v != "given-token" {
		t.Errorf("给的是文件时用命令行给的:%q %t", v, ok)
	}
	if _, ok := file.secrets.value("apiKey"); ok {
		t.Error("给的是文件时不读钥匙串")
	}
	if got := file.settings.missing(); !slices.Equal(got, []string{"server"}) {
		t.Errorf("给的是文件、没给必填的:%v", got)
	}
	// 工具拉起的那一套把设置项和凭据接到来源封装上:握手报不报 host.settings、请求头里的占位符换不换都看它。
	host := newPluginToolHost(pluginToolEnv{}, "/fake/host", m, "", pluginHostServices{Settings: installed.settings, Secrets: installed.secrets})
	if host.source.services.Settings != installed.settings || host.source.services.Secrets != installed.secrets {
		t.Error("plugin-test 拉起的来源封装没接上设置项和凭据")
	}
	flags := pluginSecretFlags{}
	t.Setenv("LYRIMUSE_TEST_SECRET", "from-env")
	if err := flags.Set("token=LYRIMUSE_TEST_SECRET"); err != nil || flags["token"] != "from-env" {
		t.Errorf("--secret 从环境变量读值:%v %v", flags, err)
	}
	if flags.String() == "" || strings.Contains(flags.String(), "from-env") {
		t.Errorf("凭据的值不该出现在参数的打印里:%q", flags.String())
	}
	for _, bad := range []string{"token", "token=", "=X", "1bad=LYRIMUSE_TEST_SECRET", "token=LYRIMUSE_NO_SUCH_VARIABLE"} {
		if flags.Set(bad) == nil {
			t.Errorf("--secret %q 该报错", bad)
		}
	}
	values := pluginSettingFlags{}
	if err := values.Set("server=http://127.0.0.1:8080/?a=b"); err != nil || values["server"] != "http://127.0.0.1:8080/?a=b" {
		t.Errorf("--setting 的值里可以有等号:%v %v", values, err)
	}
	for _, bad := range []string{"server", "server=", "=x", "bad name=x"} {
		if values.Set(bad) == nil {
			t.Errorf("--setting %q 该报错", bad)
		}
	}
}
