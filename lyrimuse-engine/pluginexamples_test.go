package main

import (
	"maps"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"testing"
)

// officialExamplePlugins 读出仓库里的官方示例脚本(examples/lyric-plugins 下的 .js):文件名 → 全文。
func officialExamplePlugins(t *testing.T) map[string]string {
	t.Helper()
	const dir = "../examples/lyric-plugins"
	entries, err := os.ReadDir(dir)
	if err != nil {
		t.Fatal(err)
	}
	out := map[string]string{}
	for _, e := range entries {
		if e.IsDir() || !strings.HasSuffix(e.Name(), ".js") {
			continue
		}
		raw, err := os.ReadFile(filepath.Join(dir, e.Name()))
		if err != nil {
			t.Fatal(err)
		}
		out[e.Name()] = string(raw)
	}
	return out
}

// pluginGuideScripts 取出《编写说明》(docs/plugins)一种语言里带清单注释的 js 代码块,按出现的先后。
func pluginGuideScripts(t *testing.T, name string) []string {
	t.Helper()
	const dir = "../docs/plugins"
	raw, err := os.ReadFile(filepath.Join(dir, name))
	if err != nil {
		t.Fatal(err)
	}
	var out []string
	for _, m := range regexp.MustCompile("(?ms)^```js\n(.*?)^```$").FindAllStringSubmatch(string(raw), -1) {
		if strings.HasPrefix(m[1], pluginManifestMarker) {
			out = append(out, m[1])
		}
	}
	return out
}

// 官方示例只有两个,都要过这一版引擎的清单校验、一条警告都没有:接口版本或清单规则换了,这里先红。LRCLIB 示例只连
// lrclib.net、限速比默认低;自建服务器模板默认只连本机。
func TestOfficialExamplePluginsPassTheManifestRules(t *testing.T) {
	examples := officialExamplePlugins(t)
	if names := slices.Sorted(maps.Keys(examples)); !slices.Equal(names, []string{"lrclib.js", "self-hosted.js"}) {
		t.Fatalf("examples/lyric-plugins 下只许有 lrclib.js 和 self-hosted.js 两个脚本:%v", names)
	}
	manifests := map[string]*pluginManifest{}
	for name, text := range examples {
		manifest, warnings, err := parsePluginFile([]byte(text), pluginManifestOptions{})
		if err != nil {
			t.Fatalf("%s 没过清单校验:%v", name, err)
		}
		if len(warnings) != 0 || len(pluginProvidesUnbacked(manifest, text)) != 0 {
			t.Errorf("%s 不该有警告:%+v %v", name, warnings, pluginProvidesUnbacked(manifest, text))
		}
		if manifest.APIVersion != pluginAPIVersion {
			t.Errorf("%s 的 apiVersion 是 %q", name, manifest.APIVersion)
		}
		manifests[name] = manifest
	}
	lrclib := manifests["lrclib.js"]
	if want := (pluginHostRules{{Scheme: "https", Host: "lrclib.net", Port: 443}}); !slices.Equal(lrclib.Hosts, want) {
		t.Errorf("LRCLIB 示例只许连 lrclib.net:%+v", lrclib.Hosts)
	}
	if lrclib.Limits.RatePerSec >= pluginDefaultRatePerSec || lrclib.OnDemand || lrclib.SelfRequery || len(lrclib.ExternalIDs) != 0 {
		t.Errorf("LRCLIB 示例:限速要比默认低,轮次和换写法用默认,不要曲目编号:%+v", lrclib)
	}
	own := manifests["self-hosted.js"]
	if !strings.HasPrefix(own.ID, "com.example.") || len(own.ExternalIDs) != 0 {
		t.Errorf("自建服务器模板的清单:%+v", own)
	}
	for _, rule := range own.Hosts {
		if !rule.Private {
			t.Errorf("自建服务器模板默认只连本机:%+v", rule)
		}
	}
}

// 《编写说明》里带清单注释的代码块同样要过清单校验、没有警告,两种语言的逐字相同;主机只许是 example.com 下的或本机的。
func TestPluginGuideScriptsPassTheManifestRules(t *testing.T) {
	scripts := pluginGuideScripts(t, "README.md")
	if len(scripts) < 2 {
		t.Fatalf("docs/plugins/README.md 里带清单注释的 js 代码块只找到 %d 个", len(scripts))
	}
	if zh := pluginGuideScripts(t, "README.zh-CN.md"); !slices.Equal(scripts, zh) {
		t.Error("docs/plugins 两种语言里带清单注释的代码块要逐字相同")
	}
	for i, text := range scripts {
		manifest, warnings, err := parsePluginFile([]byte(text), pluginManifestOptions{})
		if err != nil {
			t.Errorf("第 %d 个代码块没过清单校验:%v", i+1, err)
			continue
		}
		if len(warnings) != 0 || len(pluginProvidesUnbacked(manifest, text)) != 0 {
			t.Errorf("第 %d 个代码块不该有警告:%+v %v", i+1, warnings, pluginProvidesUnbacked(manifest, text))
		}
		if !strings.HasPrefix(manifest.ID, "com.example.") {
			t.Errorf("第 %d 个代码块的 id 用 com.example. 开头的:%q", i+1, manifest.ID)
		}
		for _, rule := range manifest.Hosts {
			if !rule.Private && rule.Host != "example.com" && !strings.HasSuffix(rule.Host, ".example.com") {
				t.Errorf("第 %d 个代码块的主机只许是 example.com 下的或本机的:%q", i+1, rule.Host)
			}
		}
	}
}
