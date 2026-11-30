package main

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"reflect"
	"slices"
	"strings"
	"testing"
	"time"
)

// pluginFixture 是测试里往插件目录放的一个插件:清单的各项和 meta.json 的各项都能单独改。
type pluginFixture struct {
	id string
	// manifest:清单里除 id 以外的字段;nil 时是一份最小的合规清单。
	manifest map[string]any
	// body:清单注释后面的脚本正文。
	body string
	// meta:meta.json 的内容;nil 时照清单生成一份「用户确认的正是清单要的」。键的值是 nil 表示去掉这一项。
	meta map[string]any
}

func pluginFixtureManifest(id string, patch map[string]any) map[string]any {
	manifest := map[string]any{
		"id": id, "name": "Fixture " + id, "version": "1.0.0", "apiVersion": pluginAPIVersion,
		"hosts": []any{"lyrics.example"}, "provides": []any{"line"},
	}
	for key, value := range patch {
		if value == nil {
			delete(manifest, key)
		} else {
			manifest[key] = value
		}
	}
	return manifest
}

// text:plugin.js 全文。
func (f pluginFixture) text() string {
	raw, err := json.Marshal(pluginFixtureManifest(f.id, f.manifest))
	if err != nil {
		panic(err)
	}
	body := f.body
	if body == "" {
		body = "module.exports = { lyrics: { async search() { return []; } } };"
	}
	return pluginManifestMarker + " " + string(raw) + " */\n" + body + "\n"
}

// metaJSON:meta.json 全文。默认把清单要的原样记成用户确认过的。
func (f pluginFixture) metaJSON() []byte {
	manifest := pluginFixtureManifest(f.id, f.manifest)
	digest := sha256.Sum256([]byte(f.text()))
	meta := map[string]any{
		"sourceURL": "", "sha256": hex.EncodeToString(digest[:]), "installedAt": "2026-11-24T00:00:00Z",
		"hosts": manifest["hosts"],
	}
	for _, key := range []string{"limits", "rounds", "externalIds", "peerIds", "settings"} {
		if value, has := manifest[key]; has {
			meta[key] = value
		}
	}
	for key, value := range f.meta {
		if value == nil {
			delete(meta, key)
		} else {
			meta[key] = value
		}
	}
	raw, err := json.MarshalIndent(meta, "", "  ")
	if err != nil {
		panic(err)
	}
	return raw
}

// install 把这个插件写进 root 下名叫 dir 的子目录(dir 为空时用它的 id)。
func (f pluginFixture) install(t *testing.T, root, dir string) {
	t.Helper()
	if dir == "" {
		dir = f.id
	}
	if err := os.MkdirAll(filepath.Join(root, dir), 0o755); err != nil {
		t.Fatal(err)
	}
	for name, data := range map[string][]byte{pluginScriptFileName: []byte(f.text()), pluginMetaFileName: f.metaJSON()} {
		if err := os.WriteFile(filepath.Join(root, dir, name), data, 0o644); err != nil {
			t.Fatal(err)
		}
	}
}

func pluginsOn(ids ...string) map[string]bool {
	on := map[string]bool{}
	for _, id := range ids {
		on[id] = true
	}
	return on
}

func scanReasons(found []*installedPlugin) map[string]string {
	out := map[string]string{}
	for _, p := range found {
		out[p.Dir] = p.Reason
	}
	return out
}

// 一个合规、开着的插件过关:带着校验过的清单、文件全文和指纹。
func TestInstalledPluginThatPassesEveryCheckIsLoadable(t *testing.T) {
	root := t.TempDir()
	fixture := pluginFixture{id: "org.example.ok", manifest: map[string]any{
		"hosts":  []any{"lyrics.example", "http://localhost:8080"},
		"limits": map[string]any{"maxRequestsPerCall": 12, "fetchTop": 5}, "rounds": "onDemand", "externalIds": []any{"spotify"},
	}}
	fixture.install(t, root, "")
	found := scanInstalledPlugins(root, pluginsOn("org.example.ok"), nil, nil)
	if len(found) != 1 || !found[0].loadable() {
		t.Fatalf("合规的插件该过关:%+v", found)
	}
	p := found[0]
	if p.Manifest.ID != "org.example.ok" || p.Text != fixture.text() || p.Manifest.Limits.MaxRequestsPerCall != 12 || !p.Manifest.OnDemand {
		t.Errorf("过关的插件带着清单和文件全文:%+v", p.Manifest)
	}
	textDigest, metaDigest := sha256.Sum256([]byte(fixture.text())), sha256.Sum256(fixture.metaJSON())
	if want := hex.EncodeToString(textDigest[:]) + ":" + hex.EncodeToString(metaDigest[:]); p.Digest != want {
		t.Errorf("指纹是两份文件内容的 sha256:%s,期望 %s", p.Digest, want)
	}
}

// 每一道关各自的原因代码。
func TestInstalledPluginGateReasons(t *testing.T) {
	const id = "org.example.gate"
	big := strings.Repeat("x", pluginFileMaxBytes)
	cases := map[string]struct {
		fixture pluginFixture
		dir     string
		// spoil 在写完两个文件之后再动手脚。
		spoil      func(t *testing.T, dir string)
		wantReason string
		wantDetail string
	}{
		"合规":               {fixture: pluginFixture{id: id}},
		"目录名不是插件 id":       {fixture: pluginFixture{id: id}, dir: "Not An Id", wantReason: pluginNotLoadedDirName},
		"目录名只有一段":          {fixture: pluginFixture{id: id}, dir: "plugin", wantReason: pluginNotLoadedDirName},
		"plugin.js 不在":     {fixture: pluginFixture{id: id}, spoil: removeFile(pluginScriptFileName), wantReason: pluginNotLoadedUnreadable},
		"plugin.js 是符号链接":  {fixture: pluginFixture{id: id}, spoil: symlinkFile(pluginScriptFileName), wantReason: pluginNotLoadedUnreadable},
		"plugin.js 超过大小上限": {fixture: pluginFixture{id: id, body: big}, wantReason: pluginNotLoadedManifest, wantDetail: pluginManifestRuleFileSize},
		"meta.json 不在":     {fixture: pluginFixture{id: id}, spoil: removeFile(pluginMetaFileName), wantReason: pluginNotLoadedMetaMissing},
		"meta.json 是符号链接":  {fixture: pluginFixture{id: id}, spoil: symlinkFile(pluginMetaFileName), wantReason: pluginNotLoadedMetaMissing},
		"meta.json 太大": {fixture: pluginFixture{id: id}, wantReason: pluginNotLoadedMetaInvalid,
			spoil: writeFile(pluginMetaFileName, `{"pad":"`+strings.Repeat("x", pluginMetaMaxBytes)+`"}`)},
		"meta.json 不是 JSON":             {fixture: pluginFixture{id: id}, spoil: writeFile(pluginMetaFileName, "not json"), wantReason: pluginNotLoadedMetaInvalid},
		"meta.json 没有 sha256":           {fixture: pluginFixture{id: id, meta: map[string]any{"sha256": nil}}, wantReason: pluginNotLoadedMetaInvalid},
		"meta.json 的 sha256 太短":         {fixture: pluginFixture{id: id, meta: map[string]any{"sha256": "abcd"}}, wantReason: pluginNotLoadedMetaInvalid},
		"meta.json 没有 hosts":            {fixture: pluginFixture{id: id, meta: map[string]any{"hosts": nil}}, wantReason: pluginNotLoadedMetaInvalid},
		"meta.json 的 hosts 是空的":         {fixture: pluginFixture{id: id, meta: map[string]any{"hosts": []any{}}}, wantReason: pluginNotLoadedMetaInvalid},
		"meta.json 的 hosts 写法不合规":       {fixture: pluginFixture{id: id, meta: map[string]any{"hosts": []any{"ftp://x.example"}}}, wantReason: pluginNotLoadedMetaInvalid},
		"meta.json 的 limits 越界":         {fixture: pluginFixture{id: id, meta: map[string]any{"limits": map[string]any{"fetchTop": 99}}}, wantReason: pluginNotLoadedMetaInvalid},
		"meta.json 的 rounds 不认识":        {fixture: pluginFixture{id: id, meta: map[string]any{"rounds": "sometimes"}}, wantReason: pluginNotLoadedMetaInvalid},
		"meta.json 的 externalIds 不是字符串": {fixture: pluginFixture{id: id, meta: map[string]any{"externalIds": []any{1}}}, wantReason: pluginNotLoadedMetaInvalid},
		"plugin.js 被改过": {fixture: pluginFixture{id: id}, wantReason: pluginNotLoadedSHA256,
			spoil: func(t *testing.T, dir string) {
				appendFile(t, filepath.Join(dir, pluginScriptFileName), "// tampered\n")
			}},
		"sha256 大写也认":      {fixture: pluginFixture{id: id, meta: map[string]any{"sha256": strings.ToUpper(sha256Hex(pluginFixture{id: id}.text()))}}},
		"apiVersion 不是这一版": {fixture: pluginFixture{id: id, manifest: map[string]any{"apiVersion": "0.2"}}, wantReason: pluginNotLoadedAPIVersion},
		"apiVersion 是正式版":  {fixture: pluginFixture{id: id, manifest: map[string]any{"apiVersion": "1"}}, wantReason: pluginNotLoadedAPIVersion},
		"清单没过校验":           {fixture: pluginFixture{id: id, manifest: map[string]any{"provides": []any{"nonsense"}}}, wantReason: pluginNotLoadedManifest, wantDetail: pluginManifestRuleProvides},
		"清单的 id 跟目录名不一样":   {fixture: pluginFixture{id: "org.example.other"}, dir: id, wantReason: pluginNotLoadedIDMismatch, wantDetail: "manifest id is org.example.other"},
		"清单多了一个主机": {fixture: pluginFixture{id: id, manifest: map[string]any{"hosts": []any{"lyrics.example", "more.example"}},
			meta: map[string]any{"hosts": []any{"lyrics.example"}}}, wantReason: pluginNotLoadedWiderHosts},
		"清单的主机换成了明文": {fixture: pluginFixture{id: id, manifest: map[string]any{"hosts": []any{"http://lyrics.example"}},
			meta: map[string]any{"hosts": []any{"lyrics.example"}}}, wantReason: pluginNotLoadedWiderHosts},
		"清单的主机换了端口": {fixture: pluginFixture{id: id, manifest: map[string]any{"hosts": []any{"lyrics.example:8443"}},
			meta: map[string]any{"hosts": []any{"lyrics.example"}}}, wantReason: pluginNotLoadedWiderHosts},
		"清单的主机换成了通配": {fixture: pluginFixture{id: id, manifest: map[string]any{"hosts": []any{"*.lyrics.example"}},
			meta: map[string]any{"hosts": []any{"lyrics.example"}}}, wantReason: pluginNotLoadedWiderHosts},
		"确认过的主机比清单多": {fixture: pluginFixture{id: id, meta: map[string]any{"hosts": []any{"lyrics.example", "more.example"}}}},
		"应答上限比确认过的高": {fixture: pluginFixture{id: id, manifest: map[string]any{"limits": map[string]any{"maxResponseBytes": 4 << 20}},
			meta: map[string]any{"limits": map[string]any{"maxResponseBytes": 3 << 20}}}, wantReason: pluginNotLoadedWiderLimits},
		"请求数上限比确认过的高": {fixture: pluginFixture{id: id, manifest: map[string]any{"limits": map[string]any{"maxRequestsPerCall": 9}},
			meta: map[string]any{"limits": nil}}, wantReason: pluginNotLoadedWiderLimits},
		"取词条数比确认过的高": {fixture: pluginFixture{id: id, manifest: map[string]any{"limits": map[string]any{"fetchTop": 4}},
			meta: map[string]any{"limits": map[string]any{"fetchTop": 3}}}, wantReason: pluginNotLoadedWiderLimits},
		"每秒请求数比确认过的高": {fixture: pluginFixture{id: id, manifest: map[string]any{"limits": map[string]any{"ratePerSec": 1}},
			meta: map[string]any{"limits": map[string]any{"ratePerSec": 0.5}}}, wantReason: pluginNotLoadedWiderLimits},
		"限额比确认过的低": {fixture: pluginFixture{id: id, manifest: map[string]any{"limits": map[string]any{"fetchTop": 1, "ratePerSec": 0.1}},
			meta: map[string]any{"limits": map[string]any{"fetchTop": 3}}}},
		"确认的是只在前台问、清单要所有轮次": {fixture: pluginFixture{id: id, meta: map[string]any{"rounds": "onDemand"}}, wantReason: pluginNotLoadedWiderRounds},
		"确认的是所有轮次、清单只在前台问":  {fixture: pluginFixture{id: id, manifest: map[string]any{"rounds": "onDemand"}, meta: map[string]any{"rounds": "all"}}},
		"没记轮次时按所有轮次算":       {fixture: pluginFixture{id: id, manifest: map[string]any{"rounds": "all"}, meta: map[string]any{"rounds": nil}}},
		"清单多要了一种曲目编号": {fixture: pluginFixture{id: id, manifest: map[string]any{"externalIds": []any{"spotify", "appleMusic"}},
			meta: map[string]any{"externalIds": []any{"spotify"}}}, wantReason: pluginNotLoadedWiderExternalIDs},
		"没记曲目编号时一种都不许要": {fixture: pluginFixture{id: id, manifest: map[string]any{"externalIds": []any{"spotify"}},
			meta: map[string]any{"externalIds": nil}}, wantReason: pluginNotLoadedWiderExternalIDs},
	}
	for name, tc := range cases {
		t.Run(name, func(t *testing.T) {
			root := t.TempDir()
			dir := tc.dir
			if dir == "" {
				dir = tc.fixture.id
			}
			tc.fixture.install(t, root, dir)
			if tc.spoil != nil {
				tc.spoil(t, filepath.Join(root, dir))
			}
			found := scanInstalledPlugins(root, pluginsOn(dir), nil, nil)
			if len(found) != 1 || found[0].Reason != tc.wantReason {
				t.Fatalf("原因 %q(%s),期望 %q", found[0].Reason, found[0].Detail, tc.wantReason)
			}
			if tc.wantDetail != "" && found[0].Detail != tc.wantDetail {
				t.Errorf("补充 %q,期望 %q", found[0].Detail, tc.wantDetail)
			}
			if got := found[0].loadable(); got != (tc.wantReason == "") || (got && found[0].Manifest == nil) {
				t.Errorf("许不许加载 = %v,清单 %v", got, found[0].Manifest)
			}
		})
	}
}

func sha256Hex(text string) string {
	digest := sha256.Sum256([]byte(text))
	return hex.EncodeToString(digest[:])
}

func removeFile(name string) func(*testing.T, string) {
	return func(t *testing.T, dir string) {
		if err := os.Remove(filepath.Join(dir, name)); err != nil {
			t.Fatal(err)
		}
	}
}

func writeFile(name, content string) func(*testing.T, string) {
	return func(t *testing.T, dir string) {
		if err := os.WriteFile(filepath.Join(dir, name), []byte(content), 0o644); err != nil {
			t.Fatal(err)
		}
	}
}

// symlinkFile 把目录里的 name 挪到目录外面,原位留一个指过去的符号链接:内容没变,但不再是普通文件。
func symlinkFile(name string) func(*testing.T, string) {
	return func(t *testing.T, dir string) {
		moved := filepath.Join(t.TempDir(), name)
		if err := os.Rename(filepath.Join(dir, name), moved); err != nil {
			t.Fatal(err)
		}
		if err := os.Symlink(moved, filepath.Join(dir, name)); err != nil {
			t.Fatal(err)
		}
	}
}

func appendFile(t *testing.T, path, more string) {
	t.Helper()
	f, err := os.OpenFile(path, os.O_APPEND|os.O_WRONLY, 0o644)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	if _, err := f.WriteString(more); err != nil {
		t.Fatal(err)
	}
}

// 开关没开的插件不读它的文件;目录里的普通文件、指向目录的符号链接不算插件;结果按目录名排。
func TestScanInstalledPluginsReadsOnlyWhatIsSwitchedOn(t *testing.T) {
	root := t.TempDir()
	pluginFixture{id: "org.example.b"}.install(t, root, "")
	pluginFixture{id: "org.example.a"}.install(t, root, "")
	// 开关没开的那个连文件都是坏的:不读就不会报别的原因。
	if err := os.MkdirAll(filepath.Join(root, "org.example.off"), 0o755); err != nil {
		t.Fatal(err)
	}
	writeFile("stray.txt", "x")(t, root)
	if err := os.Symlink(filepath.Join(root, "org.example.a"), filepath.Join(root, "org.example.link")); err != nil {
		t.Fatal(err)
	}
	found := scanInstalledPlugins(root, pluginsOn("org.example.a", "org.example.b", "org.example.link"), nil, nil)
	want := map[string]string{"org.example.a": "", "org.example.b": "", "org.example.off": pluginNotLoadedDisabled}
	if got := scanReasons(found); !reflect.DeepEqual(got, want) {
		t.Errorf("扫出来 %v,期望 %v", got, want)
	}
	if dirs := []string{found[0].Dir, found[1].Dir, found[2].Dir}; !slices.IsSorted(dirs) {
		t.Errorf("结果该按目录名排:%v", dirs)
	}
	if scanInstalledPlugins(filepath.Join(root, "missing"), pluginsOn("org.example.a"), nil, nil) != nil {
		t.Error("插件目录不在时什么都没有")
	}
}

// 同时加载的不超过 pluginMaxLoaded 个:开着、过了关的按目录名排,后面的不加载;没开的、没过关的不占名额。
func TestScanInstalledPluginsCapsHowManyLoad(t *testing.T) {
	root := t.TempDir()
	var on []string
	for i := range pluginMaxLoaded + 2 {
		id := fmt.Sprintf("org.example.p%02d", i)
		pluginFixture{id: id}.install(t, root, "")
		on = append(on, id)
	}
	// 排在最前面的两个一个没开、一个坏的,不占名额。
	pluginFixture{id: "org.example.a-off"}.install(t, root, "")
	pluginFixture{id: "org.example.a-bad", meta: map[string]any{"sha256": strings.Repeat("0", 64)}}.install(t, root, "")
	on = append(on, "org.example.a-bad")
	found := scanInstalledPlugins(root, pluginsOn(on...), nil, nil)
	reasons := scanReasons(found)
	loaded := 0
	for i := range pluginMaxLoaded + 2 {
		id := fmt.Sprintf("org.example.p%02d", i)
		want := ""
		if i >= pluginMaxLoaded {
			want = pluginNotLoadedOverLimit
		} else {
			loaded++
		}
		if reasons[id] != want {
			t.Errorf("%s 的原因 %q,期望 %q", id, reasons[id], want)
		}
	}
	if loaded != pluginMaxLoaded || reasons["org.example.a-off"] != pluginNotLoadedDisabled || reasons["org.example.a-bad"] != pluginNotLoadedSHA256 {
		t.Errorf("加载了 %d 个,另两个的原因 %q %q", loaded, reasons["org.example.a-off"], reasons["org.example.a-bad"])
	}
	// 前面的关掉一个,排在第 11 个的就补上;超出上限是每一遍现数的。
	known := map[string]*installedPlugin{}
	for _, p := range found {
		known[p.Dir] = p
	}
	again := scanReasons(scanInstalledPlugins(root, pluginsOn(on[1:]...), known, nil))
	if again[on[0]] != pluginNotLoadedDisabled || again[on[pluginMaxLoaded]] != "" || again[on[pluginMaxLoaded+1]] != pluginNotLoadedOverLimit {
		t.Errorf("关掉一个之后:%q %q %q", again[on[0]], again[on[pluginMaxLoaded]], again[on[pluginMaxLoaded+1]])
	}
}

// 两个文件的大小和修改时刻都没变的沿用上一遍的结果、不重读;变了就重读,内容换了指纹跟着换。
func TestScanInstalledPluginsRereadsOnlyChangedFiles(t *testing.T) {
	root := t.TempDir()
	fixture := pluginFixture{id: "org.example.keep"}
	fixture.install(t, root, "")
	on := pluginsOn("org.example.keep")
	first := scanInstalledPlugins(root, on, nil, nil)
	known := map[string]*installedPlugin{first[0].Dir: first[0]}
	if second := scanInstalledPlugins(root, on, known, nil); second[0] != first[0] {
		t.Error("文件没变时沿用上一遍的那一份")
	}
	// 只动修改时刻、内容不变:重读,指纹不变。
	later := time.Now().Add(time.Hour)
	if err := os.Chtimes(filepath.Join(root, "org.example.keep", pluginScriptFileName), later, later); err != nil {
		t.Fatal(err)
	}
	touched := scanInstalledPlugins(root, on, known, nil)
	if touched[0] == first[0] || touched[0].Digest != first[0].Digest || !touched[0].loadable() {
		t.Errorf("修改时刻变了要重读,内容没变指纹不变:%+v", touched[0])
	}
	// 换一份内容(连同 meta.json):指纹变。
	pluginFixture{id: "org.example.keep", body: "module.exports = { lyrics: { async search() { return [1]; } } };"}.install(t, root, "")
	updated := scanInstalledPlugins(root, on, map[string]*installedPlugin{touched[0].Dir: touched[0]}, nil)
	if !updated[0].loadable() || updated[0].Digest == first[0].Digest {
		t.Errorf("内容换了指纹要变:%+v", updated[0])
	}
	// 只改 meta.json(确认过的东西变了):指纹也变。
	pluginFixture{id: "org.example.keep", body: "module.exports = { lyrics: { async search() { return [1]; } } };",
		meta: map[string]any{"hosts": []any{"lyrics.example", "more.example"}}}.install(t, root, "")
	remeta := scanInstalledPlugins(root, on, map[string]*installedPlugin{updated[0].Dir: updated[0]}, nil)
	if !remeta[0].loadable() || remeta[0].Digest == updated[0].Digest {
		t.Errorf("meta.json 换了指纹要变:%+v", remeta[0])
	}
	// 上一遍没开、这一遍开了:要读文件。
	off := scanInstalledPlugins(root, nil, nil, nil)
	if on := scanInstalledPlugins(root, on, map[string]*installedPlugin{off[0].Dir: off[0]}, nil); !on[0].loadable() {
		t.Errorf("开关打开之后要过一遍关:%+v", on[0])
	}
}

// meta.json 里引擎不读的键(App 自己放的展示用的东西:名字、版本、安装时间……)不管是什么类型都不影响解析和加载。键名
// 不分大小写地对:跟引擎读的六个键只差大小写的也算那个键,App 起键名时要避开。
func TestPluginMetaIgnoresKeysTheEngineDoesNotRead(t *testing.T) {
	const core = `"sourceURL":"https://plugins.example/a.js","sha256":"` + "abababababababababababababababababababababababababababababababab" + `",
		"hosts":["lyrics.example"],"limits":{"fetchTop":5},"rounds":"onDemand","externalIds":["spotify"]`
	plain, err := parsePluginMeta([]byte("{" + core + "}"))
	if err != nil {
		t.Fatal(err)
	}
	extras := `"name":"Example Lyrics","version":"1.2.0","installedAt":"2026-11-24T12:00:00Z","updatedAt":1763953200,"author":null,
		"enabled":false,"homepage":["https://example.com"],"confirmed":{"hosts":["evil.example"],"sha256":"x"},"apiVersion":9,"id":7,"provides":"x"`
	for name, raw := range map[string]string{"多出来的键在后面": "{" + core + "," + extras + "}", "多出来的键在前面": "{" + extras + "," + core + "}"} {
		with, err := parsePluginMeta([]byte(raw))
		if err != nil || !reflect.DeepEqual(with, plain) {
			t.Errorf("%s:解出来该跟没有这些键时一样:%+v %v", name, with, err)
		}
	}
	if _, err := parsePluginMeta([]byte(`{"Rounds":"sometimes",` + core + "}")); err != nil {
		t.Errorf("同一个键写了两遍时后面那个为准:%v", err)
	}
	if _, err := parsePluginMeta([]byte("{" + core + `,"Rounds":"sometimes"}`)); err == nil {
		t.Error("只差大小写的键名算引擎读的那个键(这里是 rounds 的取值不合规)")
	}

	root := t.TempDir()
	fixture := pluginFixture{id: "org.example.display", meta: map[string]any{
		"name": "Example Lyrics", "version": "9.9.9", "installedAt": 1763953200, "notes": map[string]any{"a": []any{1, "x", nil}}, "enabled": false,
	}}
	fixture.install(t, root, "")
	got := scanInstalledPlugins(root, pluginsOn(fixture.id), nil, nil)[0]
	if !got.loadable() || got.Manifest.Version != "1.0.0" || got.Manifest.Name != "Fixture org.example.display" {
		t.Errorf("带着展示用的键照常加载,名字和版本以清单为准:%q %q %+v", got.Reason, got.Detail, got.Manifest)
	}
}

// meta.json 里引擎读的几项:安装来源只认 https 地址的主机,限额没写的是默认值。
func TestParsePluginMeta(t *testing.T) {
	meta, err := parsePluginMeta([]byte(`{"sourceURL":"https://Plugins.Example:8443/a.js","sha256":"` + strings.Repeat("ab", 32) + `",
		"hosts":["lyrics.example","http://localhost:8080"],"limits":{"fetchTop":5},"rounds":"onDemand","externalIds":["spotify"],"extra":1}`))
	if err != nil {
		t.Fatal(err)
	}
	want := &pluginMeta{
		SHA256: strings.Repeat("ab", 32), SourceHost: "plugins.example",
		Hosts: pluginHostRules{{Scheme: "https", Host: "lyrics.example", Port: 443}, {Scheme: "http", Host: "localhost", Port: 8080, Private: true}},
		Limits: pluginLimits{MaxResponseBytes: pluginDefaultMaxResponseBytes, MaxRequestsPerCall: pluginDefaultMaxRequestsPerCall,
			FetchTop: 5, RatePerSec: pluginDefaultRatePerSec},
		OnDemand: true, ExternalIDs: []string{"spotify"},
	}
	if !reflect.DeepEqual(meta, want) {
		t.Errorf("解出来\n%+v\n期望\n%+v", meta, want)
	}
	for name, source := range map[string]string{"本地文件": "", "明文地址": "http://plugins.example/a.js", "不是地址": "::"} {
		meta, err := parsePluginMeta([]byte(`{"sourceURL":` + string(mustJSON(source)) + `,"sha256":"` + strings.Repeat("ab", 32) + `","hosts":["a.example"]}`))
		if err != nil || meta.SourceHost != "" || meta.OnDemand || len(meta.ExternalIDs) != 0 {
			t.Errorf("%s:安装来源不是 https 地址时主机为空、别的是默认值:%+v %v", name, meta, err)
		}
	}
	// 清单的 updateURL 可以指向安装来源的主机:meta.json 记的来源要传到清单校验那里。
	root := t.TempDir()
	fixture := pluginFixture{id: "org.example.update", manifest: map[string]any{"updateURL": "https://plugins.example/a.js"}}
	fixture.install(t, root, "")
	if got := scanInstalledPlugins(root, pluginsOn(fixture.id), nil, nil)[0]; got.Reason != pluginNotLoadedManifest || got.Detail != pluginManifestRuleUpdateURL {
		t.Errorf("没记安装来源时 updateURL 指向别的主机过不了清单校验:%q %q", got.Reason, got.Detail)
	}
	fixture.meta = map[string]any{"sourceURL": "https://plugins.example/a.js"}
	fixture.install(t, root, "")
	if got := scanInstalledPlugins(root, pluginsOn(fixture.id), nil, nil)[0]; !got.loadable() {
		t.Errorf("记了安装来源之后 updateURL 可以指向它:%q %q", got.Reason, got.Detail)
	}
}
