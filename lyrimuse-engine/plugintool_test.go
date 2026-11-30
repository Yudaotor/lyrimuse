package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"slices"
	"sort"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"testing/synctest"
	"time"

	"github.com/Yudaotor/lyrimuse/lyrimuse-engine/internal/testbin"
)

// plugin-validate、plugin-test 两个子命令的用例。大多数拿假的 plugin-host 进程(sourceScript 照脚本应答)在 synctest
// 气泡里跑;最后两条起真的 plugin-host、打本机的假上游。

// toolFixture 是这些用例的一套环境:假进程、假内核,插件目录和插件文件都在同一个临时目录下。
type toolFixture struct {
	t      *testing.T
	env    pluginToolEnv
	hosts  *fakeHosts
	kernel *fakeHostKernel
	// root:临时目录;插件目录是它下面的 plugins/。
	root string
	// hostAsked / registers:找了几次可执行文件、换了几次登记表。
	hostAsked, registers atomic.Int64
	hostErr              error
	// closeCode:假进程被引擎正常关掉连接时的退出码。
	closeCode int
	// stderr:不为空时,假进程一拉起来就往 stderr 写这一行。
	stderr string
}

func newToolFixture(t *testing.T, script sourceScript) *toolFixture {
	t.Helper()
	useFreshOutboundState(t)
	f := &toolFixture{t: t, hosts: &fakeHosts{t: t, script: script}, kernel: newFakeHostKernel(), root: t.TempDir()}
	f.env = pluginToolEnv{
		hostPath: func() (string, error) {
			f.hostAsked.Add(1)
			return "/fake/" + pluginHostBinaryName, f.hostErr
		},
		launch: func(path string, stderrLine func(string)) (pluginHostHandle, error) {
			if path != "/fake/"+pluginHostBinaryName {
				t.Errorf("拉起的该是找到的那个可执行文件,给的是 %q", path)
			}
			h, err := f.hosts.launch(stderrLine)
			if err == nil {
				h.(*fakeHostHandle).closeCode.Store(int32(f.closeCode))
				if f.stderr != "" {
					stderrLine(f.stderr)
				}
			}
			return h, err
		},
		kernel:     f.kernel.kernel(),
		pluginsDir: filepath.Join(f.root, pluginsDirName),
		register: func(providers []LyricProvider) error {
			f.registers.Add(1)
			return setDynamicLyricProviders(providers)
		},
	}
	t.Cleanup(func() { _ = setDynamicLyricProviders(nil) })
	return f
}

// write 把一个夹具插件写成文件,返回路径。
func (f *toolFixture) write(fixture pluginFixture) string {
	f.t.Helper()
	path := filepath.Join(f.root, fixture.id+".js")
	if err := os.WriteFile(path, []byte(fixture.text()), 0o644); err != nil {
		f.t.Fatal(err)
	}
	return path
}

// files:root 和引擎自己的数据目录、缓存目录下现在有哪些文件。
func (f *toolFixture) files() []string {
	f.t.Helper()
	var found []string
	for _, dir := range []string{f.root, configDir(), cacheDir()} {
		_ = filepath.WalkDir(dir, func(path string, d fs.DirEntry, err error) error {
			if err == nil && !d.IsDir() {
				found = append(found, path)
			}
			return nil
		})
	}
	sort.Strings(found)
	return found
}

// allExited:拉起过的假进程都结束了。
func (f *toolFixture) allExited() bool {
	for i := range f.hosts.launched() {
		if !f.hosts.handle(i).exited() {
			return false
		}
	}
	return true
}

func toolIssueCodes(issues []pluginToolIssue) string {
	parts := []string{}
	for _, issue := range issues {
		part := issue.Stage + ":" + issue.Code
		if issue.Field != "" {
			part += "@" + issue.Field
		}
		if issue.Limit != "" {
			part += "#" + issue.Limit
		}
		parts = append(parts, part)
	}
	return strings.Join(parts, " ")
}

// jsonKeys:v 写成 JSON 之后顶层(prefix 为空)或者某一栏下面有哪些键,按字母序。
func jsonKeys(t *testing.T, v any, path ...string) string {
	t.Helper()
	var decoded any
	if err := json.Unmarshal(mustJSON(v), &decoded); err != nil {
		t.Fatal(err)
	}
	for _, step := range path {
		switch node := decoded.(type) {
		case map[string]any:
			decoded = node[step]
		case []any:
			i, _ := strconv.Atoi(step)
			decoded = node[i]
		}
	}
	object, _ := decoded.(map[string]any)
	keys := make([]string, 0, len(object))
	for k := range object {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	return strings.Join(keys, ",")
}

// ---- plugin-validate ----

// 清单的每一条规则没过都是「不通过」(退出码 1),错误代码是清单的规则代码;静态核对不拉进程、不找 plugin-host。
func TestPluginValidateReportsManifestRules(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		f := newToolFixture(t, sourceScript{})
		for _, c := range []struct {
			name     string
			manifest map[string]any
			want     string
		}{
			{"apiVersion 不是这一版", map[string]any{"apiVersion": "0.2"}, "manifest:api_version@apiVersion"},
			{"apiVersion 缺了", map[string]any{"apiVersion": nil}, "manifest:api_version@apiVersion"},
			{"minLyrimuse 不是 semver", map[string]any{"minLyrimuse": "next"}, "manifest:min_lyrimuse@minLyrimuse"},
			{"limits 超出范围", map[string]any{"limits": map[string]any{"fetchTop": 6}}, "manifest:limits@limits.fetchTop"},
			{"limits 类型不对", map[string]any{"limits": map[string]any{"maxResponseBytes": "big"}}, "manifest:limits@limits.maxResponseBytes"},
			{"hosts 带路径", map[string]any{"hosts": []any{"lyrics.example/api"}}, "manifest:hosts@hosts[0]"},
			{"hosts 为空", map[string]any{"hosts": []any{}}, "manifest:hosts@hosts"},
			{"本机主机没带端口", map[string]any{"hosts": []any{"http://localhost"}}, "manifest:hosts_private_port@hosts[0]"},
			{"内网地址没带端口", map[string]any{"hosts": []any{"lyrics.example", "192.168.1.20"}}, "manifest:hosts_private_port@hosts[1]"},
			{"通配写法不对", map[string]any{"hosts": []any{"*.example"}}, "manifest:hosts_wildcard@hosts[0]"},
			{"requery 取值不对", map[string]any{"requery": "both"}, "manifest:requery@requery"},
			{"rounds 取值不对", map[string]any{"rounds": "sometimes"}, "manifest:rounds@rounds"},
			{"externalIds 不是字符串数组", map[string]any{"externalIds": []any{1}}, "manifest:external_ids@externalIds"},
			{"provides 有不认识的", map[string]any{"provides": []any{"line", "karaoke"}}, "manifest:provides@provides"},
			{"id 不是反向域名", map[string]any{"name": "x"}, ""},
		} {
			fixture := pluginFixture{id: "org.example.rules", manifest: c.manifest}
			report, code := pluginValidate(f.env, f.write(fixture), pluginValidateOptions{})
			if c.want == "" {
				if code != pluginToolExitOK || !report.OK {
					t.Errorf("%s:合规的清单该通过:%d %s", c.name, code, toolIssueCodes(report.Errors))
				}
				continue
			}
			if got := toolIssueCodes(report.Errors); got != c.want || code != pluginToolExitRejected || report.OK || report.Manifest != nil || report.Load.Performed {
				t.Errorf("%s:错误 %q(期望 %q),退出码 %d,ok=%v", c.name, got, c.want, code, report.OK)
			}
			if report.SHA256 == "" || report.Bytes != len(fixture.text()) {
				t.Errorf("%s:清单没过时也报文件的 sha256 和大小:%q %d", c.name, report.SHA256, report.Bytes)
			}
		}
		// 上面只有最后一个(合规的)拉过进程;--no-load 时连可执行文件都不找。
		launched, asked := f.hosts.launched(), f.hostAsked.Load()
		report, code := pluginValidate(f.env, f.write(pluginFixture{id: "org.example.static"}), pluginValidateOptions{NoLoad: true})
		if code != pluginToolExitOK || !report.OK || report.Load.Performed || len(report.Load.Exports) != 0 {
			t.Errorf("--no-load:%d %+v", code, report)
		}
		if launched != 1 || f.hosts.launched() != launched || f.hostAsked.Load() != asked {
			t.Errorf("静态核对不拉进程、不找 plugin-host:拉了 %d → %d 次,找了 %d → %d 次", launched, f.hosts.launched(), asked, f.hostAsked.Load())
		}
		// --no-load 时清单不合规照样报。
		if report, code := pluginValidate(f.env, f.write(pluginFixture{id: "org.example.rules", manifest: map[string]any{"requery": "both"}}), pluginValidateOptions{NoLoad: true}); code != pluginToolExitRejected || report.OK {
			t.Errorf("--no-load 时清单不合规:%d", code)
		}
	})
}

// minLyrimuse 跟当前的 Lyrimuse 版本比;updateURL 的主机可以是 --source-url 的主机。
func TestPluginValidateChecksAgainstThisHost(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		f := newToolFixture(t, sourceScript{})
		saved := clientVersion
		clientVersion = "1.20.0"
		t.Cleanup(func() { clientVersion = saved })
		newer := f.write(pluginFixture{id: "org.example.newer", manifest: map[string]any{"minLyrimuse": "1.21.0"}})
		if report, code := pluginValidate(f.env, newer, pluginValidateOptions{NoLoad: true}); toolIssueCodes(report.Errors) != "manifest:min_lyrimuse@minLyrimuse" || code != pluginToolExitRejected {
			t.Errorf("要更新的 Lyrimuse:%q %d", toolIssueCodes(report.Errors), code)
		}
		older := f.write(pluginFixture{id: "org.example.older", manifest: map[string]any{"minLyrimuse": "1.20.0"}})
		if report, code := pluginValidate(f.env, older, pluginValidateOptions{NoLoad: true}); code != pluginToolExitOK || report.Manifest.MinLyrimuse != "1.20.0" {
			t.Errorf("正好够新:%q %d", toolIssueCodes(report.Errors), code)
		}
		updating := f.write(pluginFixture{id: "org.example.updating", manifest: map[string]any{"updateURL": "https://downloads.example/plugin.js"}})
		if report, code := pluginValidate(f.env, updating, pluginValidateOptions{NoLoad: true}); toolIssueCodes(report.Errors) != "manifest:update_url@updateURL" || code != pluginToolExitRejected {
			t.Errorf("updateURL 的主机不在 hosts 里、也没给来源:%q %d", toolIssueCodes(report.Errors), code)
		}
		for source, want := range map[string]int{
			"https://Downloads.Example/plugin.js": pluginToolExitOK,
			"http://downloads.example/plugin.js":  pluginToolExitRejected,
			"https://elsewhere.example/plugin.js": pluginToolExitRejected,
		} {
			if report, code := pluginValidate(f.env, updating, pluginValidateOptions{NoLoad: true, SourceURL: source}); code != want {
				t.Errorf("--source-url %s:退出码 %d,期望 %d(%s)", source, code, want, toolIssueCodes(report.Errors))
			}
		}
	})
}

// 通过时的输出:清单的各项原样带出来,另有解析过的主机规则、调高的限额;警告不影响通过。字段名钉在这里,App 照着解析。
func TestPluginValidateReportShape(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		f := newToolFixture(t, sourceScript{load: func(p *rpcPeer, request map[string]any) {
			p.reply(request, map[string]any{"apiVersion": "0.1", "exports": map[string]any{"lyrics": []any{"search"}}})
		}})
		fixture := pluginFixture{id: "org.example.shape", manifest: map[string]any{
			"version": "2.3.4", "author": "A <b> & c", "homepage": "https://lyrics.example/about", "description": "Fixture",
			"hosts":    []any{"Lyrics.Example", "*.cdn.example", "http://localhost:8080", "https://10.0.0.5:8443"},
			"provides": []any{"word", "line", "translation"}, "rounds": "onDemand", "requery": "self",
			"externalIds": []any{"spotify", "tidal", "appleMusic"},
			"peerIds":     []any{"qqMusic", "spotify"},
			"limits":      map[string]any{"maxResponseBytes": 4194304, "maxRequestsPerCall": 8, "fetchTop": 5, "ratePerSec": 0.5, "burst": 9},
			"probe":       map[string]any{"title": "Probe Song", "artist": "Probe Artist", "durationSecs": 180},
			"updateURL":   "https://lyrics.example/plugin.js", "futureField": true,
			"settings": []any{
				map[string]any{"name": "server", "type": "text", "label": " Server address ", "placeholder": "http://127.0.0.1:8080", "required": true},
				map[string]any{"name": "token", "type": "secret", "label": "Access token", "description": "From the admin page"},
			},
		}, body: `module.exports = { lyrics: { async search() { return [{ id: "1", title: "t", artist: "a", lyrics: { lines: "" } }]; } } };`}
		path := f.write(fixture)
		report, code := pluginValidate(f.env, path, pluginValidateOptions{})
		if code != pluginToolExitOK || !report.OK || len(report.Errors) != 0 {
			t.Fatalf("该通过:%d %s", code, toolIssueCodes(report.Errors))
		}
		want := &pluginManifestReport{
			ID: "org.example.shape", Name: "Fixture org.example.shape", Version: "2.3.4", APIVersion: "0.1",
			Author: "A <b> & c", Homepage: "https://lyrics.example/about", Description: "Fixture",
			Hosts: []string{"Lyrics.Example", "*.cdn.example", "http://localhost:8080", "https://10.0.0.5:8443"},
			HostRules: []pluginHostRuleReport{
				{Scheme: "https", Host: "lyrics.example", Port: 443},
				{Scheme: "https", Host: "cdn.example", Port: 443, Wildcard: true},
				{Scheme: "http", Host: "localhost", Port: 8080, Private: true},
				{Scheme: "https", Host: "10.0.0.5", Port: 8443, Private: true},
			},
			Provides: []string{"word", "line", "translation"}, Rounds: "onDemand", Requery: "self",
			ExternalIDs:  []string{"spotify", "appleMusic"},
			PeerIDs:      []string{"qqMusic"},
			Limits:       pluginLimitsReport{MaxResponseBytes: 4194304, MaxRequestsPerCall: 8, FetchTop: 5, RatePerSec: 0.5},
			RaisedLimits: []string{"maxResponseBytes", "fetchTop"},
			Probe:        &pluginProbeReport{Title: "Probe Song", Artist: "Probe Artist", DurationSecs: 180},
			UpdateURL:    "https://lyrics.example/plugin.js",
			Settings: []pluginSettingReport{
				{Name: "server", Type: "text", Label: "Server address", Placeholder: "http://127.0.0.1:8080", Required: true},
				{Name: "token", Type: "secret", Label: "Access token", Description: "From the admin page"},
			},
		}
		if !reflect.DeepEqual(report.Manifest, want) {
			t.Errorf("清单\n%+v\n期望\n%+v", report.Manifest, want)
		}
		if got := toolIssueCodes(report.Warnings); got != "manifest:unknown_external_id@externalIds manifest:unknown_peer_id@peerIds manifest:unknown_limit@limits.burst manifest:unknown_field@futureField "+
			"manifest:provides_unbacked@provides manifest:provides_unbacked@provides" {
			t.Errorf("警告 %q", got)
		}
		if !reflect.DeepEqual(report.Load, pluginLoadReport{Performed: true, Exports: []string{"search"}}) {
			t.Errorf("加载 %+v", report.Load)
		}
		raw, _ := os.ReadFile(path)
		if report.SHA256 != fmt.Sprintf("%x", sha256.Sum256(raw)) || report.Bytes != len(raw) {
			t.Errorf("sha256 / 大小:%s %d", report.SHA256, report.Bytes)
		}
		// 默认值:什么都没写的清单。
		plain, _ := pluginValidate(f.env, f.write(pluginFixture{id: "org.example.plain"}), pluginValidateOptions{NoLoad: true})
		if m := plain.Manifest; m.Rounds != "all" || m.Requery != "host" || len(m.RaisedLimits) != 0 || len(m.ExternalIDs) != 0 || m.Probe != nil ||
			m.Limits != (pluginLimitsReport{MaxResponseBytes: 2 << 20, MaxRequestsPerCall: 8, FetchTop: 3, RatePerSec: 1}) {
			t.Errorf("默认值 %+v", m)
		}
		// 字段名。
		var out bytes.Buffer
		writePluginToolReport(&out, report)
		if !strings.Contains(out.String(), `"author": "A <b> & c"`) || !json.Valid(out.Bytes()) {
			t.Errorf("输出是缩进的 JSON,尖括号原样:%s", out.String())
		}
		for path, keys := range map[string]string{
			"":                     "bytes,errors,load,manifest,ok,sha256,warnings",
			"manifest":             "apiVersion,author,description,externalIds,homepage,hostRules,hosts,id,limits,name,peerIds,probe,provides,raisedLimits,requery,rounds,settings,updateURL,version",
			"manifest/hostRules/0": "host,port,private,scheme,wildcard",
			"manifest/limits":      "fetchTop,maxRequestsPerCall,maxResponseBytes,ratePerSec",
			"manifest/probe":       "artist,durationSecs,title",
			"manifest/settings/0":  "label,name,placeholder,required,type",
			"manifest/settings/1":  "description,label,name,required,type",
			"load":                 "exports,performed",
			"warnings/0":           "code,detail,field,stage",
		} {
			var steps []string
			if path != "" {
				steps = strings.Split(path, "/")
			}
			if got := jsonKeys(t, report, steps...); got != keys {
				t.Errorf("输出里 %q 的字段是 %s,期望 %s", path, got, keys)
			}
		}
		empty, _ := pluginValidate(f.env, filepath.Join(f.root, "missing.js"), pluginValidateOptions{})
		if raw := string(mustJSON(empty)); !strings.Contains(raw, `"warnings":[]`) || !strings.Contains(raw, `"load":{"performed":false}`) || strings.Contains(raw, `"manifest"`) {
			t.Errorf("没有内容的栏:%s", raw)
		}
	})
}

// 文件读不了是工具这一头的错(退出码 2);文件太大是清单规则 file_size(退出码 1)。符号链接不跟。
func TestPluginValidateFileProblems(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		f := newToolFixture(t, sourceScript{})
		good := f.write(pluginFixture{id: "org.example.good"})
		link := filepath.Join(f.root, "link.js")
		if err := os.Symlink(good, link); err != nil {
			t.Fatal(err)
		}
		big := filepath.Join(f.root, "big.js")
		if err := os.WriteFile(big, append([]byte(pluginFixture{id: "org.example.big"}.text()), bytes.Repeat([]byte("/"), pluginFileMaxBytes)...), 0o644); err != nil {
			t.Fatal(err)
		}
		bare := filepath.Join(f.root, "bare.js")
		if err := os.WriteFile(bare, []byte("module.exports = {};\n"), 0o644); err != nil {
			t.Fatal(err)
		}
		for path, want := range map[string]string{
			filepath.Join(f.root, "missing.js"): "2 file:unreadable",
			link:                                "2 file:unreadable",
			f.root:                              "2 file:unreadable",
			big:                                 "1 manifest:file_size",
			bare:                                "1 manifest:header",
			good:                                "0 ",
		} {
			report, code := pluginValidate(f.env, path, pluginValidateOptions{NoLoad: true})
			if got := strconv.Itoa(code) + " " + toolIssueCodes(report.Errors); got != want {
				t.Errorf("%s:%q,期望 %q", filepath.Base(path), got, want)
			}
		}
	})
}

// 在 plugin-host 里加载一次:导出了什么照报;脚本加载不了是「不通过」,错误代码是它的加载错误码或者进程的死因;
// plugin-host 这一头的问题(找不到、起不来、沙箱没套上、握手没成)是工具出错。不管哪一种,返回时进程都收掉了。
func TestPluginValidateLoadsOnceInThePluginHost(t *testing.T) {
	loadReply := func(exports ...any) func(p *rpcPeer, request map[string]any) {
		return func(p *rpcPeer, request map[string]any) {
			p.reply(request, map[string]any{"apiVersion": "0.1", "exports": map[string]any{"lyrics": exports}})
		}
	}
	loadError := func(code int, data map[string]any) func(p *rpcPeer, request map[string]any) {
		return func(p *rpcPeer, request map[string]any) { p.fail(request, code, data) }
	}
	for _, c := range []struct {
		name string
		// arrange 布置这一例:改假进程的脚本、假内核、找不找得到可执行文件。
		arrange func(f *toolFixture)
		want    string
	}{
		{"导出了 search 和 getLyrics", func(f *toolFixture) { f.hosts.script.load = loadReply("search", "getLyrics") }, "0 exports=search,getLyrics"},
		{"只导出了 search", func(f *toolFixture) { f.hosts.script.load = loadReply("search") }, "0 exports=search"},
		{"语法错", func(f *toolFixture) {
			f.hosts.script.load = loadError(rpcPluginError, map[string]any{"code": "SYNTAX_ERROR"})
		}, "1 load:SYNTAX_ERROR"},
		{"顶层代码抛错", func(f *toolFixture) {
			f.hosts.script.load = loadError(rpcPluginError, map[string]any{"code": "LOAD_FAILED"})
		}, "1 load:LOAD_FAILED"},
		{"没导出 lyrics.search", func(f *toolFixture) {
			f.hosts.script.load = loadError(rpcPluginError, map[string]any{"code": "BAD_EXPORTS"})
		}, "1 load:BAD_EXPORTS"},
		{"加载结果里没有 search", func(f *toolFixture) { f.hosts.script.load = loadReply("getLyrics") }, "1 load:load_failed"},
		{"顶层代码跑太久", func(f *toolFixture) {
			f.hosts.script.load = loadError(rpcResourceExhausted, map[string]any{"limit": "jsTime"})
		}, "1 load:load_failed#jsTime"},
		{"顶层代码吃太多内存", func(f *toolFixture) {
			f.hosts.script.load = loadError(rpcResourceExhausted, map[string]any{"limit": "memory"})
		}, "1 load:load_failed#memory"},
		{"加载时进程以 86 退出", func(f *toolFixture) {
			f.hosts.script.load = func(p *rpcPeer, _ map[string]any) { f.hosts.handleOf(p).die(pluginHostExitMemory) }
		}, "1 load:memory_exceeded"},
		{"加载时进程以 87 退出", func(f *toolFixture) {
			f.hosts.script.load = func(p *rpcPeer, _ map[string]any) { f.hosts.handleOf(p).die(pluginHostExitUnresponsive) }
		}, "1 load:unresponsive_script"},
		{"加载时进程的运行时 fatal", func(f *toolFixture) {
			f.hosts.script.load = func(p *rpcPeer, _ map[string]any) { f.hosts.handleOf(p).die(pluginHostExitRuntimeFatal) }
		}, "1 load:runtime_fatal"},
		{"加载时进程以别的退出码崩了", func(f *toolFixture) {
			f.hosts.script.load = func(p *rpcPeer, _ map[string]any) { f.hosts.handleOf(p).die(3) }
		}, "1 load:load_failed"},
		{"找不到 plugin-host", func(f *toolFixture) { f.hostErr = errPluginHostMissing }, "2 host:host_unavailable launched=0"},
		{"进程起不来", func(f *toolFixture) { f.hosts.fail = errors.New("exec format error") }, "2 host:launch_failed launched=0"},
		{"内核说它不在沙箱里", func(f *toolFixture) { f.kernel.sandboxed.Store(false) }, "2 host:sandbox_unverified"},
		{"它自报没套沙箱", func(f *toolFixture) {
			f.hosts.script.handshake = func(result map[string]any) { result["hostInfo"].(map[string]any)["sandbox"] = "none" }
		}, "2 host:handshake_failed"},
		{"沙箱没套上(退出码 70)", func(f *toolFixture) {
			f.closeCode = pluginHostExitSandboxNotApplied
			f.hosts.script.handshake = func(result map[string]any) { result["protocolVersion"] = "9.9" }
		}, "2 host:sandbox_not_applied"},
		{"握手谈不拢", func(f *toolFixture) {
			f.hosts.script.handshake = func(result map[string]any) { result["protocolVersion"] = "9.9" }
		}, "2 host:handshake_failed"},
	} {
		t.Run(c.name, func(t *testing.T) {
			synctest.Test(t, func(t *testing.T) {
				f := newToolFixture(t, sourceScript{})
				c.arrange(f)
				before := f.files()
				path := f.write(pluginFixture{id: "org.example.loaded"})
				report, code := pluginValidate(f.env, path, pluginValidateOptions{})
				got := strconv.Itoa(code) + " " + toolIssueCodes(report.Errors)
				if report.Load.Performed {
					got += "exports=" + strings.Join(report.Load.Exports, ",")
				}
				if f.hosts.launched() == 0 {
					got += " launched=0"
				}
				if got != c.want {
					t.Errorf("得到 %q,期望 %q", got, c.want)
				}
				if report.OK != (code == pluginToolExitOK) || report.Load.Performed != report.OK || report.Manifest == nil {
					t.Errorf("ok=%v performed=%v", report.OK, report.Load.Performed)
				}
				synctest.Wait()
				if !f.allExited() || f.hosts.launched() > 1 {
					t.Errorf("返回时进程都该收掉、只拉一次:拉了 %d 次", f.hosts.launched())
				}
				if after := f.files(); !slices.Equal(after, append(before, path)) && !slices.Equal(after, sortedWith(before, path)) {
					t.Errorf("除了给它的那个文件,不该多出文件:%v", after)
				}
				if f.registers.Load() != 0 || len(registeredPlugins()) != 0 {
					t.Error("plugin-validate 不碰登记表")
				}
			})
		})
	}
}

func sortedWith(list []string, extra string) []string {
	out := append(slices.Clone(list), extra)
	sort.Strings(out)
	return out
}

// 加载时不给网络、不给落盘的存储:接的是一律拒绝的网络出口和只在内存里的存储。
func TestPluginValidateLoadsOffline(t *testing.T) {
	services := pluginValidateServices()
	if resp, err := services.HTTP.Do(context.Background(), &pluginHTTPRequest{Method: http.MethodGet}); err == nil || resp != nil {
		t.Errorf("网络出口该一律拒绝:%v %v", resp, err)
	}
	if _, denied := services.Gate.Admit(time.Now(), false, time.Hour); denied == nil {
		t.Error("闸该一律不放行")
	}
	if _, ok := services.Storage.(*pluginMemoryStorage); !ok {
		t.Errorf("存储该只在内存里:%T", services.Storage)
	}
	body := goFuncSource(t, "pluginvalidatecli.go", "pluginValidate")
	if !containsCode(body, "newPluginToolHost(env, hostPath, manifest, string(text), pluginValidateServices())") || strings.Contains(body, "newPluginOutbound(") ||
		strings.Contains(body, "newPluginFileStorage(") {
		t.Error("pluginValidate 加载插件时只许给 pluginValidateServices() 那一组能力")
	}
	// 经协议问一遍:就算有调用在途,host/fetch 也发不出去。
	synctest.Test(t, func(t *testing.T) {
		p := newRPCPeer(t)
		c := p.startClient(rpcTestManifest(t, nil), pluginValidateServices(), pluginEngineLimits{}, nil)
		done, request := p.searchAsync(c, context.Background(), c.beginTask(time.Now().Add(time.Hour), false), twoStageTrack{})
		msg := p.ask("host/fetch", map[string]any{"call": rpcCallID(request), "request": map[string]any{"url": "https://lyrics.example/x"}})
		if code, _ := rpcErrorOf(msg); code != rpcThrottled {
			t.Errorf("host/fetch 该被拒:%v", msg)
		}
		p.reply(request, map[string]any{"items": []any{}})
		<-done
	})
}

// provides 跟脚本对一遍:声明了、脚本里找不到对应字段名的才报;脚本里一个正文字段名都没有时判不了、一项都不报。
func TestPluginProvidesUnbacked(t *testing.T) {
	manifest := func(provides ...string) *pluginManifest { return &pluginManifest{Provides: provides} }
	header := pluginManifestMarker + ` {"provides":["word","lines","words","plain","translation"]} */` + "\n"
	for _, c := range []struct {
		name     string
		provides []string
		body     string
		want     string
	}{
		{"逐字没有着落", []string{"word", "line"}, `return { lines: lrc };`, "word"},
		{"逐字也算逐行", []string{"word", "line"}, `return { words: { format: "ttml", text } };`, ""},
		{"带引号的键", []string{"word"}, `return { "words": w };`, ""},
		{"方括号取", []string{"plain"}, `out["plain"] = text;`, ""},
		{"几项都没有", []string{"line", "plain", "translation", "romanization", "instrumental", "songwriters"}, `return { lines };`,
			"plain,translation,romanization,instrumental,songwriters"},
		{"都有", []string{"line", "plain", "translation", "romanization", "instrumental", "songwriters"},
			`return { lines, plain, translation: { lang, lrc }, romanization: { lrc }, instrumental: false, songwriters: [] };`, ""},
		{"背景人声和对唱不判", []string{"line", "background", "duet"}, `return { lines };`, ""},
		{"原样交回上游的 JSON:判不了", []string{"word", "line", "translation"}, `return res.body.items;`, ""},
		{"字段名只是别的标识符的一部分", []string{"word"}, `const keywords = 1; return { lines: guidelines };`, "word"},
		{"清单注释里的字样不算", []string{"word", "line"}, `return res.body;`, ""},
		{"注释掉的也算有(保守)", []string{"word"}, "// words\nreturn { lines };", ""},
	} {
		if got := strings.Join(pluginProvidesUnbacked(manifest(c.provides...), header+c.body), ","); got != c.want {
			t.Errorf("%s:%q,期望 %q", c.name, got, c.want)
		}
	}
	if got := pluginProvidesUnbacked(manifest("word"), `return { lines };`); len(got) != 1 {
		t.Errorf("没有清单注释时整份都算正文:%v", got)
	}
}

// 命令行:位置参数和开关可以混着写;用法不对是工具出错,stdout 上仍然是一份 JSON。
func TestPluginToolCommandLines(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "p.js")
	if err := os.WriteFile(path, []byte(pluginFixture{id: "org.example.cli"}.text()), 0o644); err != nil {
		t.Fatal(err)
	}
	run := func(cli func([]string, *bytes.Buffer, *bytes.Buffer) int, args ...string) (int, map[string]any) {
		var stdout, stderr bytes.Buffer
		code := cli(args, &stdout, &stderr)
		var report map[string]any
		if err := json.Unmarshal(stdout.Bytes(), &report); err != nil {
			t.Fatalf("%v:stdout 不是一份 JSON:%v\n%s", args, err, stdout.String())
		}
		return code, report
	}
	validate := func(args []string, stdout, stderr *bytes.Buffer) int {
		return runPluginValidateCLI(args, stdout, stderr)
	}
	test := func(args []string, stdout, stderr *bytes.Buffer) int { return runPluginTestCLI(args, stdout, stderr) }
	for _, args := range [][]string{{"--no-load", path}, {path, "--no-load"}, {"-no-load", path}, {path, "--no-load", "--source-url", "https://x.example/p.js"},
		{"--source-url=https://x.example/p.js", path, "--no-load"}} {
		if code, report := run(validate, args...); code != pluginToolExitOK || report["ok"] != true {
			t.Errorf("plugin-validate %v:%d %v", args, code, report["errors"])
		}
	}
	usage := func(report map[string]any) bool {
		issues, _ := report["errors"].([]any)
		first, _ := issues[0].(map[string]any)
		return len(issues) == 1 && first["stage"] == "usage" && first["code"] == "usage" && report["ok"] == false
	}
	for _, args := range [][]string{{}, {"--no-load"}, {path, path, "--no-load"}, {path, "--no-such-flag"}} {
		if code, report := run(validate, args...); code != pluginToolExitToolError || !usage(report) {
			t.Errorf("plugin-validate %v 该是用法错误:%d %v", args, code, report)
		}
	}
	for _, args := range [][]string{{}, {path}, {path, "--title", " "}, {"--title", "x"}, {path, path, "--title", "x"}, {path, "--title", "x", "--duration", "-1"},
		{path, "--title", "x", "--duration", "long"}, {path, "--title", "x", "--external-id", "spotify"}, {path, "--title", "x", "--external-id", "tidal=1"},
		{path, "--title", "x", "--external-id", "=1"}, {path, "--title", "x", "--isrc", "not-an-isrc"},
		{path, "--title", "x", "--external-id", "spotify=4uLU"}, {path, "--title", "x", "--external-id", "kuwo=MUSIC_6680"},
		{path, "--title", "x", "--peer-id", "netease=abc"}, {path, "--title", "x", "--peer-id", "spotify=4uLU6hMCjMI75M1A2tKUQC"}} {
		if code, report := run(test, args...); code != pluginToolExitToolError || !usage(report) {
			t.Errorf("plugin-test %v 该是用法错误:%d %v", args, code, report)
		}
	}
	ids := pluginExternalIDFlags{}
	if err := errors.Join(ids.Set("spotify=4uLU6hMCjMI75M1A2tKUQC"), ids.Set("kkbox=a-b_c")); err != nil ||
		!reflect.DeepEqual(map[string]string(ids), map[string]string{"spotify": "4uLU6hMCjMI75M1A2tKUQC", "kkbox": "a-b_c"}) {
		t.Errorf("--external-id:%v %v", ids, err)
	}
	if ids.Set("appleMusic=14=4") == nil || ids.Set("amazonMusic=b0abcdefgh") == nil || len(ids) != 2 {
		t.Errorf("--external-id 形状不对的不收:%v", ids)
	}
	peers := pluginPeerIDFlags{}
	if err := errors.Join(peers.Set("netease=1901371647"), peers.Set("qqMusic=002bbbbCCCCddd")); err != nil || len(peers) != 2 || peers.Set("netease=abc") == nil || peers.Set("kugou=7") == nil {
		t.Errorf("--peer-id:%v %v", peers, err)
	}
	for arg, file := range map[string]bool{"plugin.js": true, "./org.example.a": true, "/tmp/x": true, "dir/org.example.a": true, "P.JS": true,
		"org.example.a": false, "org.example.jsx": false} {
		if pluginTestIsFile(arg) != file {
			t.Errorf("%q 是文件 = %v", arg, !file)
		}
	}
	if pluginToolExitOK != 0 || pluginToolExitRejected != 1 || pluginToolExitToolError != 2 {
		t.Error("退出码是 0 / 1 / 2")
	}
	for name, want := range map[string]string{"plugin-validate": "pluginToolMain(runPluginValidateCLI, os.Args[2:]) return }", "plugin-test": "pluginToolMain(runPluginTestCLI, os.Args[2:]) return }"} {
		if main := readSource(t, "main.go"); !containsCode(main, `os.Args[1] == "`+name+`" { `+want) {
			t.Errorf("main.go 里 %s 该接到它的子命令上", name)
		}
	}
	if !containsCode(readSource(t, "plugintoolhost.go"), "func pluginToolMain(run func(args []string, stdout, stderr io.Writer) int, args []string) { os.Exit(run(args, os.Stdout, os.Stderr)) }") {
		t.Error("pluginToolMain 该拿子命令的返回值当进程的退出码")
	}
}

// ---- plugin-test ----

// toolSearchScript:假 plugin-host 对 lyrics/search 交 items,对 lyrics/getLyrics 按条目的 id 在 lyrics 里找;calls 记下每次
// 调用的参数。
type toolSearchScript struct {
	mu     sync.Mutex
	calls  []map[string]any
	items  func(search map[string]any) []any
	lyrics map[string]any
	// during:每次调用应答之前先做的事(发 host/* 请求)。
	during func(p *rpcPeer, request map[string]any)
}

func (s *toolSearchScript) script() sourceScript {
	return sourceScript{call: func(p *rpcPeer, request map[string]any) {
		params, _ := request["params"].(map[string]any)
		s.mu.Lock()
		s.calls = append(s.calls, map[string]any{"method": request["method"], "params": params})
		s.mu.Unlock()
		if s.during != nil {
			s.during(p, request)
		}
		if request["method"] == "lyrics/search" {
			query, _ := params["query"].(map[string]any)
			search, _ := query["search"].(map[string]any)
			p.reply(request, map[string]any{"items": s.items(search)})
			return
		}
		item, _ := params["item"].(map[string]any)
		switch found := s.lyrics[item["id"].(string)].(type) {
		case nil:
			p.fail(request, rpcPluginError, map[string]any{"code": "NOT_FOUND"})
		case string:
			p.fail(request, rpcPluginError, map[string]any{"code": found})
		default:
			p.reply(request, map[string]any{"lyrics": found})
		}
	}}
}

func (s *toolSearchScript) searches() []string {
	s.mu.Lock()
	defer s.mu.Unlock()
	var out []string
	for _, call := range s.calls {
		if call["method"] != "lyrics/search" {
			continue
		}
		query, _ := call["params"].(map[string]any)["query"].(map[string]any)
		search, _ := query["search"].(map[string]any)
		attempt, _ := query["attempt"].(map[string]any)
		out = append(out, fmt.Sprintf("%v|%v|%v|%v/%v", attempt["variant"], search["title"], search["artist"], attempt["index"], attempt["count"]))
	}
	return out
}

const toolLRC = "[00:01.00]Paper lanterns in the rain\n[00:05.50]Drifting slowly down the lane\n[00:10.25]Every light a small refrain\n"

var toolTrack = pluginTestTrack{Title: "Paper Lanterns (Remastered)", Artist: "Lyrimuse Test Band & Guest", Album: "Fixtures", DurationSecs: 215}

func toolItem(id, title, artist string, extra map[string]any) map[string]any {
	item := map[string]any{"id": id, "title": title, "artist": artist}
	for k, v := range extra {
		item[k] = v
	}
	return item
}

// 完整的一遍:换写法重搜的每一次、每条过没过闸和原因、取了哪几份和各自的结论、挑了哪份、各类歌词有没有,都在输出里。
func TestPluginTestReportsTheWholeTwoStageFlow(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		yes, no := true, false
		script := &toolSearchScript{
			items: func(search map[string]any) []any {
				if search["artist"] != "" {
					return []any{toolItem("0", "Another Song", "Lyrimuse Test Band", nil)}
				}
				return []any{
					toolItem("live", "Paper Lanterns (Live)", "Lyrimuse Test Band", nil),
					toolItem("other", "Paper Lanterns", "Someone Else", map[string]any{"album": "Elsewhere"}),
					toolItem("long", "Paper Lanterns", "Lyrimuse Test Band", map[string]any{"durationSecs": 300}),
					toolItem("unsynced", "Paper Lanterns", "Lyrimuse Test Band", map[string]any{"hasSynced": no}),
					toolItem("gone", "Paper Lanterns", "Lyrimuse Test Band", map[string]any{"durationSecs": 214}),
					toolItem("plain", "Paper Lanterns", "Lyrimuse Test Band", map[string]any{"hasSynced": yes}),
					toolItem("inline", "Paper Lanterns", "Lyrimuse Test Band", map[string]any{"album": "Fixtures", "durationSecs": 216,
						"lyrics": map[string]any{"lines": toolLRC, "plain": "Paper lanterns", "translation": map[string]any{"lang": "zh-Hans", "lrc": toolLRC}, "songwriters": []any{"A", "B"}}}),
					toolItem("extra", "Paper Lanterns", "Lyrimuse Test Band", nil),
				}
			},
			lyrics: map[string]any{"plain": map[string]any{"plain": "Paper lanterns in the rain"}, "gone": "UNAVAILABLE"},
		}
		f := newToolFixture(t, script.script())
		path := f.write(pluginFixture{id: "org.example.flow", manifest: map[string]any{"limits": map[string]any{"fetchTop": 3}}})
		report, code := pluginTest(f.env, path, toolTrack)
		if code != pluginToolExitOK || !report.OK || len(report.Errors) != 0 {
			t.Fatalf("该问完:%d %s", code, toolIssueCodes(report.Errors))
		}
		if got := script.searches(); !slices.Equal(got, []string{"primary|Paper Lanterns|Lyrimuse Test Band|1/3", "titleOnly|Paper Lanterns||2/3"}) {
			t.Errorf("搜了这几次:%v", got)
		}
		if !reflect.DeepEqual(report.Outcome, &pluginTestOutcome{Status: taskFound, SideFailure: taskUnavailable}) {
			t.Errorf("结论 %+v", report.Outcome)
		}
		if !reflect.DeepEqual(report.Picked, &pluginTestItemRef{ID: "inline", Title: "Paper Lanterns", Artist: "Lyrimuse Test Band", Album: "Fixtures", DurationSecs: 216}) {
			t.Errorf("挑中的 %+v", report.Picked)
		}
		wantLyrics := &pluginTestLyrics{Synced: true, Translation: true, TranslationLang: "zh-Hans", Songwriters: 2, Lines: 3,
			Preview: []string{"[00:01.00]Paper lanterns in the rain", "[00:05.50]Drifting slowly down the lane", "[00:10.25]Every light a small refrain"}}
		if !reflect.DeepEqual(report.Lyrics, wantLyrics) {
			t.Errorf("歌词 %+v", report.Lyrics)
		}
		if len(report.Searches) != 2 {
			t.Fatalf("两次搜索:%+v", report.Searches)
		}
		first, second := report.Searches[0], report.Searches[1]
		if first.Index != 1 || first.Count != 3 || first.Variant != searchVariantPrimary || first.Title != "Paper Lanterns" || first.Artist != "Lyrimuse Test Band" ||
			first.ItemCount != 1 || first.Accepted != 0 || first.Error != nil || first.Items[0].Reason != gateReasonTitle || first.Items[0].Fetched {
			t.Errorf("第一次 %+v", first)
		}
		if second.Index != 2 || second.Variant != searchVariantTitleOnly || second.Artist != "" || second.ItemCount != 8 || second.Accepted != 5 {
			t.Errorf("第二次 %+v", second)
		}
		type row struct {
			id, reason              string
			accepted, fetched, pick bool
			status                  string
		}
		var rows []row
		for _, item := range second.Items {
			r := row{id: item.ID, reason: item.Reason, accepted: item.Accepted, fetched: item.Fetched, pick: item.Picked}
			if item.Result != nil {
				r.status = item.Result.Status
			}
			rows = append(rows, r)
		}
		wantRows := []row{
			{id: "live", reason: gateReasonVersion},
			{id: "other", reason: gateReasonArtist},
			{id: "long", reason: gateReasonDuration},
			{id: "unsynced", accepted: true},
			{id: "gone", accepted: true, fetched: true, status: taskUnavailable},
			{id: "plain", accepted: true, fetched: true, status: taskFound},
			{id: "inline", accepted: true, fetched: true, pick: true, status: taskFound},
			{id: "extra", accepted: true},
		}
		if !reflect.DeepEqual(rows, wantRows) {
			t.Errorf("各条\n%+v\n期望\n%+v", rows, wantRows)
		}
		items := second.Items
		if items[3].HasSynced == nil || *items[3].HasSynced || items[5].HasSynced == nil || !*items[5].HasSynced || items[4].HasSynced != nil ||
			!items[6].InlineLyrics || items[5].InlineLyrics || !items[5].Result.Plain || items[5].Result.Synced || !items[6].Result.Synced || items[6].Result.Plain {
			t.Errorf("各条的标记 %+v", items)
		}
		if report.Plugin == nil || report.Plugin.ID != "org.example.flow" || report.Plugin.Source != "plugin:org.example.flow" || report.Plugin.Installed ||
			report.Plugin.Version != "1.0.0" || len(report.Plugin.SHA256) != 64 || !reflect.DeepEqual(report.Track, toolTrack) {
			t.Errorf("插件和曲目 %+v %+v", report.Plugin, report.Track)
		}
		if report.RequestCount != 0 || len(report.Requests) != 0 || report.Cooldown.Active || len(report.LimitsHit) != 0 || len(report.Matches) != 0 {
			t.Errorf("没发请求:%+v", report)
		}
		for path, keys := range map[string]string{
			"":                          "cooldown,elapsedMs,errors,hostLog,limitsHit,logs,lyrics,matches,ok,outcome,picked,plugin,requestCount,requests,searches,track,warnings",
			"plugin":                    "id,installed,name,sha256,source,version",
			"track":                     "album,artist,durationSecs,title",
			"outcome":                   "corrected,sideFailure,status",
			"picked":                    "album,artist,durationSecs,id,title",
			"lyrics":                    "background,instrumental,lines,noLyrics,plain,preview,romanization,songwriters,synced,translation,translationLang,word",
			"searches/1":                "accepted,artist,count,elapsedMs,index,itemCount,items,title,variant",
			"searches/1/items/6":        "accepted,album,artist,durationSecs,fetched,id,inlineLyrics,picked,result,title",
			"searches/1/items/3":        "accepted,artist,fetched,hasSynced,id,inlineLyrics,picked,title",
			"searches/1/items/0":        "accepted,artist,fetched,id,inlineLyrics,picked,reason,title",
			"searches/1/items/6/result": "plain,status,synced,word",
			"cooldown":                  "active",
		} {
			var steps []string
			if path != "" {
				steps = strings.Split(path, "/")
			}
			if got := jsonKeys(t, report, steps...); got != keys {
				t.Errorf("输出里 %q 的字段是 %s,期望 %s", path, got, keys)
			}
		}
	})
}

// 各种结论:没搜到(宿主纠正成 SKIPPED)、纯音乐和有歌没词只认名次最前的、取词出错、搜索出错。
func TestPluginTestOutcomes(t *testing.T) {
	item := func(id string) map[string]any { return toolItem(id, "Paper Lanterns", "Lyrimuse Test Band", nil) }
	for _, c := range []struct {
		name   string
		items  []any
		lyrics map[string]any
		search string
		want   string
	}{
		{"一条都没搜到:宿主纠正", []any{}, nil, "", "SKIPPED corrected searches=3"},
		{"名次最前的是纯音乐", []any{item("a"), item("b")}, map[string]any{"a": map[string]any{"instrumental": true}}, "", "INSTRUMENTAL picked=a instrumental searches=1 first=INSTRUMENTAL"},
		{"名次最前的有歌没词", []any{item("a")}, map[string]any{"a": map[string]any{"noLyrics": true}}, "", "SKIPPED corrected searches=1 first=NO_LYRICS"},
		{"取词出错", []any{item("a")}, map[string]any{"a": "AUTH_FAILED"}, "", "AUTH_FAILED searches=1 first=AUTH_FAILED"},
		{"逐字", []any{item("a")}, map[string]any{"a": map[string]any{"words": map[string]any{"format": "timeline", "lines": []any{
			map[string]any{"start": 1000, "end": 2000, "text": "Paper", "words": []any{map[string]any{"start": 1000, "end": 2000, "text": "Paper"}}},
			map[string]any{"start": 2000, "end": 3000, "text": "lanterns"}, map[string]any{"start": 3000, "end": 4000, "text": "rain"}}}}}, "",
			"FOUND picked=a synced word searches=1 first=FOUND"},
		{"只有纯文本", []any{item("a")}, map[string]any{"a": map[string]any{"plain": "Paper lanterns\nin the rain"}}, "", "FOUND picked=a plain searches=1 first=FOUND"},
		{"搜索出错", nil, nil, "NEEDS_SETUP", "NEEDS_SETUP searches=1 error=NEEDS_SETUP"},
	} {
		t.Run(c.name, func(t *testing.T) {
			synctest.Test(t, func(t *testing.T) {
				script := &toolSearchScript{items: func(map[string]any) []any { return c.items }, lyrics: c.lyrics}
				wired := script.script()
				if c.search != "" {
					wired.call = func(p *rpcPeer, request map[string]any) {
						p.fail(request, rpcPluginError, map[string]any{"code": c.search})
					}
				}
				f := newToolFixture(t, wired)
				report, code := pluginTest(f.env, f.write(pluginFixture{id: "org.example.outcome"}), toolTrack)
				if code != pluginToolExitOK || !report.OK {
					t.Fatalf("问完了就是 0:%d %s", code, toolIssueCodes(report.Errors))
				}
				got := report.Outcome.Status
				if report.Outcome.Corrected {
					got += " corrected"
				}
				if report.Picked != nil {
					got += " picked=" + report.Picked.ID
				}
				if l := report.Lyrics; l != nil {
					for name, has := range map[string]bool{" synced": l.Synced, " word": l.Word, " plain": l.Plain, " instrumental": l.Instrumental} {
						if has {
							got += name
						}
					}
				}
				got += " searches=" + strconv.Itoa(len(report.Searches))
				last := report.Searches[len(report.Searches)-1]
				if last.Error != nil {
					got += " error=" + last.Error.Status
				}
				if len(last.Items) > 0 && last.Items[0].Result != nil {
					got += " first=" + last.Items[0].Result.Status
				}
				for _, part := range strings.Fields(c.want) {
					if !strings.Contains(" "+got+" ", " "+part+" ") {
						t.Errorf("得到 %q,期望里有 %q", got, part)
					}
				}
				if len(strings.Fields(got)) != len(strings.Fields(c.want)) {
					t.Errorf("得到 %q,期望 %q", got, c.want)
				}
				if (report.Picked == nil) != (report.Lyrics == nil) {
					t.Errorf("挑中了才有歌词那一栏:%+v %+v", report.Picked, report.Lyrics)
				}
			})
		})
	}
}

// 被限流、对方只让等一下:等完整个重来一次,两次都记进输出;挑中的只标在最后那一次里。
func TestPluginTestRecordsARateLimitedRetry(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		fetches := 0
		f := newToolFixture(t, sourceScript{call: func(p *rpcPeer, request map[string]any) {
			if request["method"] == "lyrics/search" {
				p.reply(request, map[string]any{"items": []any{toolItem("a", "Paper Lanterns", "Lyrimuse Test Band", nil)}})
				return
			}
			if fetches++; fetches == 1 {
				p.fail(request, rpcPluginError, map[string]any{"code": "RATE_LIMITED", "retryAfter": 1})
				return
			}
			p.reply(request, map[string]any{"lyrics": map[string]any{"instrumental": true}})
		}})
		report, code := pluginTest(f.env, f.write(pluginFixture{id: "org.example.retried"}), toolTrack)
		if code != pluginToolExitOK || report.Outcome.Status != taskInstrumental || len(report.Searches) != 2 || report.ElapsedMs < 1000 {
			t.Fatalf("等完重来一次:%d %s", code, mustJSONString(report))
		}
		first, second := report.Searches[0].Items[0], report.Searches[1].Items[0]
		if first.Picked || first.Result == nil || first.Result.Status != taskRateLimited || !second.Picked || second.Result.Status != taskInstrumental ||
			report.Picked == nil || report.Picked.ID != "a" || !report.Lyrics.Instrumental {
			t.Errorf("两次搜索 %s", mustJSONString(report.Searches))
		}
	})
}

// 脚本发的每个请求、每次 ctx.match、写的日志都记进输出;白名单外的主机照样被拒;每次调用的请求数照清单的上限。
func TestPluginTestRecordsRequestsMatchesAndLogs(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		script := &toolSearchScript{items: func(map[string]any) []any { return []any{} }}
		script.during = func(p *rpcPeer, request map[string]any) {
			call := rpcCallID(request)
			p.send(map[string]any{"method": "host/log", "params": map[string]any{"call": call, "level": "warn", "message": "fixture <says> hi"}})
			p.ask("host/match", map[string]any{"call": call, "items": []any{
				toolItem("1", "Paper Lanterns", "Lyrimuse Test Band", nil), toolItem("2", "Paper Lanterns", "Someone Else", nil), map[string]any{"title": 5},
			}})
			for _, target := range []string{"https://not-declared.example/x", "ftp://lyrics.example/x", "https://not-declared.example/y", "https://not-declared.example/z",
				"https://not-declared.example/z"} {
				p.ask("host/fetch", map[string]any{"call": call, "request": map[string]any{"url": target, "method": "post"}})
			}
		}
		f := newToolFixture(t, script.script())
		path := f.write(pluginFixture{id: "org.example.recorded", manifest: map[string]any{"requery": "self", "limits": map[string]any{"maxRequestsPerCall": 3}}})
		report, code := pluginTest(f.env, path, toolTrack)
		if code != pluginToolExitOK || report.Outcome.Status != taskUnavailable || !report.Outcome.Corrected {
			t.Fatalf("请求都没拿到应答:宿主纠正成 UNAVAILABLE:%d %+v", code, report.Outcome)
		}
		if got := script.searches(); !slices.Equal(got, []string{"primary|Paper Lanterns|Lyrimuse Test Band|1/1"}) {
			t.Errorf("requery: self 只搜一次:%v", got)
		}
		wantRequests := []pluginTestRequest{
			{Method: "POST", URL: "https://not-declared.example/x", Error: &pluginTestRequestError{Code: rpcDenied, Message: "host is not in manifest.hosts", Reason: "hostNotAllowed"}},
			{Method: "POST", URL: "ftp://lyrics.example/x", Error: &pluginTestRequestError{Code: rpcInvalidParams, Message: "invalid params: url must be an absolute http(s) URL without credentials"}},
			{Method: "POST", URL: "https://not-declared.example/y", Error: &pluginTestRequestError{Code: rpcDenied, Message: "host is not in manifest.hosts", Reason: "hostNotAllowed"}},
			{Method: "POST", URL: "https://not-declared.example/z", Error: &pluginTestRequestError{Code: rpcResourceExhausted, Message: "too many requests in this call", Limit: "requestsPerCall"}},
			{Method: "POST", URL: "https://not-declared.example/z", Error: &pluginTestRequestError{Code: rpcResourceExhausted, Message: "too many requests in this call", Limit: "requestsPerCall"}},
		}
		if !reflect.DeepEqual(report.Requests, wantRequests) || report.RequestCount != 5 {
			t.Errorf("请求\n%+v\n期望\n%+v", mustJSONString(report.Requests), mustJSONString(wantRequests))
		}
		if !slices.Equal(report.LimitsHit, []string{"requestsPerCall"}) {
			t.Errorf("撞到的限额 %v", report.LimitsHit)
		}
		wantMatch := []pluginTestMatch{{Asked: 3, Accepted: 1, Verdicts: []pluginTestMatchResult{
			{Title: "Paper Lanterns", Artist: "Lyrimuse Test Band", Accepted: true},
			{Title: "Paper Lanterns", Artist: "Someone Else", Reason: gateReasonArtist},
			{Reason: "invalid"},
		}}}
		if !reflect.DeepEqual(report.Matches, wantMatch) {
			t.Errorf("ctx.match %+v", report.Matches)
		}
		if !slices.Equal(report.Logs, []string{"lyrics: plugin org.example.recorded [warn] fixture <says> hi"}) {
			t.Errorf("脚本日志 %v", report.Logs)
		}
		for path, keys := range map[string]string{
			"requests/0":           "bytes,elapsedMs,error,method,redirected,status,url",
			"requests/0/error":     "code,message,reason",
			"requests/3/error":     "code,limit,message",
			"matches/0":            "accepted,asked,verdicts",
			"matches/0/verdicts/1": "accepted,artist,reason,title",
		} {
			if got := jsonKeys(t, report, strings.Split(path, "/")...); got != keys {
				t.Errorf("输出里 %q 的字段是 %s,期望 %s", path, got, keys)
			}
		}
	})
}

func mustJSONString(v any) string { return string(mustJSON(v)) }

// 检索词照一轮真搜索的口径:交给脚本的是原样的标签,另多一种归一过的写法(全角字母折成半角)。
func TestPluginTestNormalizesTheQueryLikeARealRound(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		script := &toolSearchScript{items: func(map[string]any) []any { return []any{} }}
		f := newToolFixture(t, script.script())
		wide := "\uff21\uff22\uff23 Lanterns"
		if _, code := pluginTest(f.env, f.write(pluginFixture{id: "org.example.folded"}), pluginTestTrack{Title: wide, Artist: "Lyrimuse Test Band"}); code != pluginToolExitOK {
			t.Fatalf("退出码 %d", code)
		}
		want := []string{"primary|" + wide + "|Lyrimuse Test Band|1/3", "titleOnly|" + wide + "||2/3", "normalized|ABC Lanterns|Lyrimuse Test Band|3/3"}
		if got := script.searches(); !slices.Equal(got, want) {
			t.Errorf("搜了这几次:%v", got)
		}
	})
}

// 输出里歌词那一栏、请求那一栏各项怎么来的。
func TestPluginTestReportDetails(t *testing.T) {
	long := strings.Repeat("\u7eb8", 200)
	lyrics := pluginTestLyricsOf(SourceResult{lyr: "one\n\n  two  \n" + long + "\nfour\nfive\nsix\nseven\n", plainOnly: true, roma: "r", bg: "b", sourceURL: "https://lyrics.example/1"})
	want := &pluginTestLyrics{Plain: true, Romanization: true, Background: true, Lines: 7, PageURL: "https://lyrics.example/1",
		Preview: []string{"one", "two", strings.Repeat("\u7eb8", pluginTestPreviewRunes), "four", "five"}}
	if !reflect.DeepEqual(lyrics, want) || pluginTestPreviewLines != 5 || pluginTestPreviewRunes != 120 {
		t.Errorf("歌词 %+v", lyrics)
	}
	if got := pluginTestLyricsOf(SourceResult{lyr: "[00:01.00]a", yrc: "y", tr: "t", trLang: "ja", instrumental: true, trackFoundNoLyrics: true, songwriters: []string{"x"}}); !got.Synced || !got.Word || got.Plain ||
		!got.Translation || got.TranslationLang != "ja" || !got.Instrumental || !got.NoLyrics || got.Songwriters != 1 {
		t.Errorf("各类歌词 %+v", got)
	}
	throttled := func(reason string, retryAfterMs any) pluginFetchTrace {
		return pluginFetchTrace{Method: "GET", URL: "https://lyrics.example/x", Elapsed: 1500 * time.Millisecond,
			Fault: newPluginWireError(rpcThrottled, "throttled", "reason", reason, "retryAfterMs", retryAfterMs)}
	}
	for _, c := range []struct {
		trace pluginFetchTrace
		hit   string
		want  pluginTestRequest
	}{
		{throttled("rate", int64(700)), "rate", pluginTestRequest{Method: "GET", URL: "https://lyrics.example/x", ElapsedMs: 1500,
			Error: &pluginTestRequestError{Code: rpcThrottled, Message: "throttled", Reason: "rate", RetryAfterMs: 700}}},
		{throttled("budget", 900), "budget", pluginTestRequest{Method: "GET", URL: "https://lyrics.example/x", ElapsedMs: 1500,
			Error: &pluginTestRequestError{Code: rpcThrottled, Message: "throttled", Reason: "budget", RetryAfterMs: 900}}},
		{pluginFetchTrace{Method: "GET", URL: "https://lyrics.example/x", Fault: newPluginWireError(rpcDenied, "no", "reason", "hostNotAllowed")}, "",
			pluginTestRequest{Method: "GET", URL: "https://lyrics.example/x", Error: &pluginTestRequestError{Code: rpcDenied, Message: "no", Reason: "hostNotAllowed"}}},
		{pluginFetchTrace{Method: "GET", URL: "https://lyrics.example/x", Fault: newPluginWireError(rpcResourceExhausted, "big", "limit", "responseBytes")}, "responseBytes",
			pluginTestRequest{Method: "GET", URL: "https://lyrics.example/x", Error: &pluginTestRequestError{Code: rpcResourceExhausted, Message: "big", Limit: "responseBytes"}}},
		{pluginFetchTrace{Method: "POST", URL: "https://lyrics.example/x", Status: 200, FinalURL: "https://lyrics.example/x", Bytes: 9}, "",
			pluginTestRequest{Method: "POST", URL: "https://lyrics.example/x", Status: 200, Bytes: 9}},
		{pluginFetchTrace{Method: "GET", URL: "https://lyrics.example/x", Status: 200, FinalURL: "https://lyrics.example/y", Redirected: true}, "",
			pluginTestRequest{Method: "GET", URL: "https://lyrics.example/x", Status: 200, FinalURL: "https://lyrics.example/y", Redirected: true}},
	} {
		if got, hit := pluginTestRequestOf(c.trace); !reflect.DeepEqual(got, c.want) || hit != c.hit {
			t.Errorf("请求 %s(撞到 %q),期望 %s(%q)", mustJSONString(got), hit, mustJSONString(c.want), c.hit)
		}
	}
	if got := pluginTestTail(make([]string, pluginTestMaxLogs+5)); len(got) != pluginTestMaxLogs || pluginTestMaxLogs != 200 {
		t.Errorf("日志只留最后 %d 行:%d", pluginTestMaxLogs, len(got))
	}
}

// --external-id 给的编号只把清单声明过的键交给脚本;没给时查询里没有这一栏。
func TestPluginTestPassesDeclaredExternalIDs(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		for _, c := range []struct {
			given map[string]string
			want  string
		}{
			{map[string]string{"spotify": "4uLU6hMCjMI75M1A2tKUQC", "appleMusic": "1440", "youtube": "dQw4w9WgXcQ"}, `{"appleMusic":"1440","spotify":"4uLU6hMCjMI75M1A2tKUQC"}`},
			{map[string]string{"youtube": "dQw4w9WgXcQ"}, `null`},
			{nil, `null`},
		} {
			script := &toolSearchScript{items: func(map[string]any) []any { return []any{} }}
			f := newToolFixture(t, script.script())
			track := toolTrack
			track.ExternalIDs = c.given
			path := f.write(pluginFixture{id: "org.example.ids", manifest: map[string]any{"externalIds": []any{"appleMusic", "spotify"}, "requery": "self"}})
			if _, code := pluginTest(f.env, path, track); code != pluginToolExitOK {
				t.Fatalf("退出码 %d", code)
			}
			query, _ := script.calls[0]["params"].(map[string]any)["query"].(map[string]any)
			if got := string(mustJSON(query["externalIds"])); got != c.want {
				t.Errorf("给 %v:脚本看到 %s,期望 %s", c.given, got, c.want)
			}
		}
	})
}

// plugin-test 只在这个进程里:问的时候来源登记在这个进程的登记表里,问完撤掉;不看实验总开关;不写任何文件(给的是
// 文件时连存储都只在内存里);返回时 plugin-host 已经收掉。
func TestPluginTestLeavesNothingBehind(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		var during []string
		script := &toolSearchScript{items: func(map[string]any) []any { return []any{} }}
		script.during = func(p *rpcPeer, request map[string]any) {
			during = registeredPlugins()
			call := rpcCallID(request)
			p.ask("host/storage.set", map[string]any{"call": call, "key": "visits", "value": 1})
			got := p.ask("host/storage.get", map[string]any{"call": call, "key": "visits"})
			if string(mustJSON(got["result"])) != `{"found":true,"value":1}` {
				t.Errorf("存储:%v", got)
			}
		}
		f := newToolFixture(t, script.script())
		featuresRef().LyricPlugins = lyricPluginSettings{}
		path := f.write(pluginFixture{id: "org.example.clean", manifest: map[string]any{"requery": "self"}})
		before := f.files()
		report, code := pluginTest(f.env, path, toolTrack)
		synctest.Wait()
		if code != pluginToolExitOK || report.Outcome == nil {
			t.Fatalf("实验总开关关着照样测:%d %s", code, toolIssueCodes(report.Errors))
		}
		if !slices.Equal(during, []string{"plugin:org.example.clean"}) || len(registeredPlugins()) != 0 || f.registers.Load() != 2 {
			t.Errorf("问的时候登记着 %v,问完撤掉(现在 %v),换了 %d 次登记表", during, registeredPlugins(), f.registers.Load())
		}
		if after := f.files(); !slices.Equal(after, before) {
			t.Errorf("不该多出文件:%v → %v", before, after)
		}
		if f.hosts.launched() != 1 || !f.allExited() {
			t.Errorf("拉一个进程、返回时已经收掉:%d", f.hosts.launched())
		}
		for _, name := range []string{"pluginTest", "openPluginTestRun", "pluginTestAsk"} {
			body := goFuncSource(t, "plugintestcli.go", name)
			for _, forbidden := range []string{"features()", "loadLyricPluginsOnce", "storeEnrich", "saveEnrich", "trackEnrichment(", "startLyricPlugins"} {
				if strings.Contains(body, forbidden) {
					t.Errorf("%s 里不该出现 %s", name, forbidden)
				}
			}
		}
		if !containsCode(goFuncSource(t, "plugintestcli.go", "pluginTestAsk"), "run.provider.resolveTask(ctx,") ||
			!containsCode(goFuncSource(t, "plugintestcli.go", "pluginTest"), "asked := pluginTestAsk(run, track)") {
			t.Error("pluginTest 直接问这个来源的适配器,不经一轮搜索的收集和缓存")
		}
	})
}

// 给已装的插件 id:过加载时的把关(它自己的开关和实验总开关除外),存储是它目录里的 storage.json、问完落盘。
func TestPluginTestOfAnInstalledPlugin(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		script := &toolSearchScript{items: func(map[string]any) []any { return []any{} }}
		script.during = func(p *rpcPeer, request map[string]any) {
			call := rpcCallID(request)
			got := p.ask("host/storage.get", map[string]any{"call": call, "key": "visits"})
			visits := 0.0
			if result, _ := got["result"].(map[string]any); result["found"] == true {
				visits = result["value"].(float64)
			}
			p.ask("host/storage.set", map[string]any{"call": call, "key": "visits", "value": visits + 1})
		}
		f := newToolFixture(t, script.script())
		const id = "org.example.installed"
		pluginFixture{id: id, manifest: map[string]any{"requery": "self"}}.install(t, f.env.pluginsDir, "")
		pluginFixture{id: "org.example.tampered", meta: map[string]any{"sha256": strings.Repeat("0", 64)}}.install(t, f.env.pluginsDir, "")
		pluginFixture{id: "org.example.wider", manifest: map[string]any{"hosts": []any{"lyrics.example", "more.example"}},
			meta: map[string]any{"hosts": []any{"lyrics.example"}}}.install(t, f.env.pluginsDir, "")
		featuresRef().LyricPlugins = lyricPluginSettings{}
		storage := filepath.Join(f.env.pluginsDir, id, pluginStorageFileName)
		for visit := 1; visit <= 2; visit++ {
			report, code := pluginTest(f.env, id, toolTrack)
			if code != pluginToolExitOK || !report.Plugin.Installed || report.Plugin.ID != id {
				t.Fatalf("第 %d 遍:%d %s", visit, code, toolIssueCodes(report.Errors))
			}
			if raw, err := os.ReadFile(storage); err != nil || string(raw) != `{"version":1,"entries":{"visits":{"value":`+strconv.Itoa(visit)+`}}}`+"\n" {
				t.Errorf("第 %d 遍之后的存储文件:%s %v", visit, raw, err)
			}
		}
		for target, want := range map[string]string{
			"org.example.tampered": "1 install:sha256_mismatch",
			"org.example.wider":    "1 install:wider_hosts",
			"org.example.missing":  "1 install:unreadable",
			"Not.An.Id":            "1 install:dir_name",
		} {
			launched := f.hosts.launched()
			report, code := pluginTest(f.env, target, toolTrack)
			if got := strconv.Itoa(code) + " " + toolIssueCodes(report.Errors); got != want || report.OK || report.Outcome != nil || f.hosts.launched() != launched {
				t.Errorf("%s:%q,期望 %q", target, got, want)
			}
		}
	})
}

// 跑不起来的几种:清单不合规、脚本加载不了是插件的问题(1);找不到 plugin-host、沙箱没套上是工具出错(2);登记表不收是 1。
func TestPluginTestFailuresBeforeTheFlow(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		f := newToolFixture(t, sourceScript{load: func(p *rpcPeer, request map[string]any) {
			p.fail(request, rpcPluginError, map[string]any{"code": "SYNTAX_ERROR"})
		}})
		good := f.write(pluginFixture{id: "org.example.unloadable"})
		report, code := pluginTest(f.env, good, toolTrack)
		synctest.Wait()
		if got := strconv.Itoa(code) + " " + toolIssueCodes(report.Errors); got != "1 load:SYNTAX_ERROR" || report.OK || report.Outcome != nil || !f.allExited() || len(registeredPlugins()) != 0 {
			t.Errorf("脚本加载不了:%q", got)
		}
		bad := f.write(pluginFixture{id: "org.example.bad", manifest: map[string]any{"hosts": []any{"http://localhost"}}})
		if report, code := pluginTest(f.env, bad, toolTrack); strconv.Itoa(code)+" "+toolIssueCodes(report.Errors) != "1 manifest:hosts_private_port@hosts[0]" || report.Plugin != nil {
			t.Errorf("清单不合规:%d %s", code, toolIssueCodes(report.Errors))
		}
		if report, code := pluginTest(f.env, filepath.Join(f.root, "missing.js"), toolTrack); strconv.Itoa(code)+" "+toolIssueCodes(report.Errors) != "2 file:unreadable" {
			t.Errorf("文件读不了:%d %s", code, toolIssueCodes(report.Errors))
		}
		f.kernel.sandboxed.Store(false)
		if report, code := pluginTest(f.env, good, toolTrack); strconv.Itoa(code)+" "+toolIssueCodes(report.Errors) != "2 host:sandbox_unverified" {
			t.Errorf("沙箱复核没过:%d %s", code, toolIssueCodes(report.Errors))
		}
		f.hostErr = errPluginHostMissing
		launched := f.hosts.launched()
		if report, code := pluginTest(f.env, good, toolTrack); strconv.Itoa(code)+" "+toolIssueCodes(report.Errors) != "2 host:host_unavailable" || f.hosts.launched() != launched {
			t.Errorf("找不到 plugin-host:%d %s", code, toolIssueCodes(report.Errors))
		}
		f.hostErr = nil
		f.env.register = func(providers []LyricProvider) error {
			if len(providers) > 0 {
				return &dynamicSourceError{Source: "plugin:org.example.unloadable", Rule: "duplicate_name"}
			}
			return nil
		}
		if report, code := pluginTest(f.env, good, toolTrack); strconv.Itoa(code)+" "+toolIssueCodes(report.Errors) != "1 install:rejected" || report.Errors[0].Detail != "duplicate_name" ||
			f.hosts.launched() != launched {
			t.Errorf("登记表不收:%d %s", code, toolIssueCodes(report.Errors))
		}
	})
}

// ---- 真的 plugin-host ----

// toolUpstream 是本机的假上游:/search 交两条(一条歌手对不上),/lyrics 按 id 交歌词,/limited 答 429。
type toolUpstream struct {
	*httptest.Server
	hits atomic.Int64
}

func newToolUpstream(t *testing.T) *toolUpstream {
	t.Helper()
	u := &toolUpstream{}
	u.Server = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		u.hits.Add(1)
		switch r.URL.Path {
		case "/search":
			_ = json.NewEncoder(w).Encode(map[string]any{"items": []any{
				toolItem("7", r.URL.Query().Get("title"), "Someone Else", nil),
				toolItem("1", r.URL.Query().Get("title"), "Lyrimuse Test Band", map[string]any{"durationSecs": 214}),
			}})
		case "/lyrics":
			_ = json.NewEncoder(w).Encode(map[string]any{"lines": toolLRC})
		case "/limited":
			w.Header().Set("Retry-After", "120")
			w.WriteHeader(http.StatusTooManyRequests)
		default:
			http.NotFound(w, r)
		}
	}))
	t.Cleanup(u.Close)
	return u
}

func toolRealBody(base string) string {
	return `const base = ` + strconv.Quote(base) + `;
module.exports = { lyrics: {
  async search(q, ctx) {
    if (q.title === "limited") { await ctx.fetch(base + "/limited"); return []; }
    if (q.title === "broken") return q.missing.field;
    if (q.title === "many") {
      for (let i = 0; i < 4; i++) { try { await ctx.fetch(base + "/missing"); } catch (e) { ctx.log("refused", e.limit); } }
      return [];
    }
    if (q.title === "visit") {
      const visits = ((await ctx.storage.get("visits")) || 0) + 1;
      await ctx.storage.set("visits", visits);
      ctx.log("visits", visits);
      return [];
    }
    const res = await ctx.fetch(base + "/search", { query: { title: q.search.title }, responseType: "json" });
    return res.body.items;
  },
  async getLyrics(item, ctx) {
    const res = await ctx.fetch(base + "/lyrics?id=" + item.id, { responseType: "json" });
    return { lines: res.body.lines };
  },
} };`
}

func toolRealEnv(t *testing.T, binary, pluginsDir string) pluginToolEnv {
	env := defaultPluginToolEnv()
	env.hostPath = func() (string, error) { return binary, nil }
	env.pluginsDir = pluginsDir
	t.Cleanup(func() { _ = setDynamicLyricProviders(nil) })
	return env
}

// 真的拉起 plugin-host、真的发请求(打本机的假上游):一遍完整的搜索加取词;请求记在这个插件的小时额度上;每次调用的
// 请求数上限、对方限流之后的冷却照旧;给文件时存储不落盘,给已装的 id 时落在它的目录里;测完一个 plugin-host 都不留。
func TestPluginTestAgainstTheRealPluginHost(t *testing.T) {
	binary, err := testbin.Build(t.TempDir(), "./cmd/plugin-host")
	if err != nil {
		t.Fatal(err)
	}
	guard, _ := useFreshOutboundState(t)
	guard.sourceBudget = lyricSourceBudgetPerHour
	upstream := newToolUpstream(t)
	root := t.TempDir()
	env := toolRealEnv(t, binary, filepath.Join(root, pluginsDirName))
	t.Cleanup(func() {
		out, _ := exec.Command("/usr/bin/pgrep", "-f", binary).Output()
		if left := strings.TrimSpace(string(out)); left != "" {
			t.Errorf("测完还留着 plugin-host 进程:%s", left)
		}
	})
	const id = "org.example.realtest"
	fixture := pluginFixture{id: id, manifest: map[string]any{"hosts": []any{upstream.URL}, "requery": "self", "limits": map[string]any{"maxRequestsPerCall": 3, "fetchTop": 1}},
		body: toolRealBody(upstream.URL)}
	// 文件就叫 plugin.js、放在一个跟插件 id 同名的目录里:长得像一个装好的插件目录,照样只按文件对待。
	path := filepath.Join(root, "loose", id, pluginScriptFileName)
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(fixture.text()), 0o644); err != nil {
		t.Fatal(err)
	}
	track := func(title string) pluginTestTrack {
		return pluginTestTrack{Title: title, Artist: "Lyrimuse Test Band", DurationSecs: 215}
	}
	hitsOf := func() int {
		guard.mu.Lock()
		defer guard.mu.Unlock()
		return len(guard.sourceHits["plugin:"+id])
	}

	report, code := pluginTest(env, path, track("Paper Lanterns"))
	if code != pluginToolExitOK || report.Outcome == nil || report.Outcome.Status != taskFound || report.Picked == nil || report.Picked.ID != "1" || !report.Lyrics.Synced || report.Lyrics.Lines != 3 {
		t.Fatalf("该问到歌词:%d %s\n%s", code, toolIssueCodes(report.Errors), mustJSONString(report))
	}
	if len(report.Searches) != 1 || report.Searches[0].ItemCount != 2 || report.Searches[0].Accepted != 1 || report.Searches[0].Items[0].Reason != gateReasonArtist ||
		!report.Searches[0].Items[1].Fetched || !report.Searches[0].Items[1].Picked {
		t.Errorf("搜索 %s", mustJSONString(report.Searches))
	}
	if report.RequestCount != 2 || report.Requests[0].Status != 200 || report.Requests[0].Method != "GET" || report.Requests[0].FinalURL != "" || report.Requests[0].Redirected || !strings.HasPrefix(report.Requests[0].URL, upstream.URL+"/search?title=") ||
		report.Requests[0].Bytes == 0 || report.Requests[1].URL != upstream.URL+"/lyrics?id=1" || upstream.hits.Load() != 2 {
		t.Errorf("请求 %s(上游收到 %d 个)", mustJSONString(report.Requests), upstream.hits.Load())
	}
	if hitsOf() != 2 {
		t.Errorf("两个请求该记在这个插件的小时额度上:%d", hitsOf())
	}
	if len(registeredPlugins()) != 0 {
		t.Errorf("问完登记撤掉:%v", registeredPlugins())
	}

	// 每次调用的请求数上限(这里是 3):第 4 个发不出去。
	report, _ = pluginTest(env, path, track("many"))
	if report.RequestCount != 4 || report.Requests[3].Error == nil || report.Requests[3].Error.Limit != "requestsPerCall" || report.Requests[2].Status != 404 ||
		!slices.Equal(report.LimitsHit, []string{"requestsPerCall"}) || report.Outcome.Status != taskNotFound || report.Outcome.Corrected ||
		!slices.Contains(report.Logs, "lyrics: plugin "+id+" [info] refused requestsPerCall") {
		t.Errorf("请求数上限 %s", mustJSONString(report))
	}

	// 给文件:存储只在内存里,两遍互不相干,插件目录里什么都没有。
	for range 2 {
		if report, _ := pluginTest(env, path, track("visit")); !slices.Contains(report.Logs, "lyrics: plugin "+id+" [info] visits 1") {
			t.Errorf("给文件时每一遍的存储都是空的:%v", report.Logs)
		}
	}
	if entries, _ := os.ReadDir(env.pluginsDir); len(entries) != 0 {
		t.Errorf("给文件时不碰插件目录:%v", entries)
	}
	if entries, _ := os.ReadDir(filepath.Dir(path)); len(entries) != 1 {
		t.Errorf("给文件时它旁边不该多出存储文件:%v", entries)
	}
	// 给已装的 id:存储落在它目录里的 storage.json。
	fixture.install(t, env.pluginsDir, "")
	for range 2 {
		if report, code := pluginTest(env, id, track("visit")); code != pluginToolExitOK || !report.Plugin.Installed {
			t.Fatalf("已装的插件:%d %s", code, toolIssueCodes(report.Errors))
		}
	}
	if raw, err := os.ReadFile(filepath.Join(env.pluginsDir, id, pluginStorageFileName)); err != nil || string(raw) != `{"version":1,"entries":{"visits":{"value":2}}}`+"\n" {
		t.Errorf("已装的插件的存储文件:%s %v", raw, err)
	}

	// 对方答 429、让等两分钟:宿主纠正成被限流,这个插件进冷却;冷却里再测,请求被挡下。
	report, _ = pluginTest(env, path, track("limited"))
	if report.Outcome.Status != taskRateLimited || !report.Outcome.Corrected || report.Outcome.RetryAfterSecs != 120 || !report.Cooldown.Active ||
		report.Cooldown.RemainingMs < 100_000 || report.Cooldown.RemainingMs > 120_000 || !slices.Equal(report.LimitsHit, []string{"cooldown"}) || report.Requests[0].Status != 429 {
		t.Errorf("被限流 %s", mustJSONString(report))
	}
	before := upstream.hits.Load()
	report, _ = pluginTest(env, path, track("Paper Lanterns"))
	if upstream.hits.Load() != before || report.RequestCount != 1 || report.Requests[0].Error == nil || report.Requests[0].Error.Code != rpcThrottled ||
		report.Requests[0].Error.Reason != "cooldown" || report.Requests[0].Error.RetryAfterMs <= 0 || !slices.Equal(report.LimitsHit, []string{"cooldown"}) {
		t.Errorf("冷却里再测 %s", mustJSONString(report))
	}
	// 这个脚本没接被挡下的请求:按被限流记,不算脚本出错。真的脚本错误在冷却里照旧是脚本出错。
	if report.Outcome.Status != taskRateLimited || report.Outcome.Corrected || report.Outcome.RetryAfterSecs < 100 || report.Outcome.RetryAfterSecs > 120 ||
		len(report.Searches) != 1 || report.Searches[0].Error == nil || report.Searches[0].Error.Status != taskRateLimited {
		t.Errorf("冷却里没接住被挡下的请求 %s", mustJSONString(report))
	}
	if report, _ = pluginTest(env, path, track("broken")); report.Outcome.Status != taskPluginError || report.RequestCount != 0 {
		t.Errorf("脚本自己出错 %s", mustJSONString(report))
	}

	// 由引擎换写法的来源:头一种写法吃到 429、脚本交空数组,引擎不再拿下一种写法去问(那一次只会被冷却挡下)。
	fixture = pluginFixture{id: "org.example.realrequery", manifest: map[string]any{"hosts": []any{upstream.URL}}, body: toolRealBody(upstream.URL)}
	requeried := filepath.Join(root, "loose", fixture.id+".js")
	if err := os.WriteFile(requeried, []byte(fixture.text()), 0o644); err != nil {
		t.Fatal(err)
	}
	before = upstream.hits.Load()
	report, _ = pluginTest(env, requeried, track("limited"))
	if report.Outcome.Status != taskRateLimited || !report.Outcome.Corrected || report.Outcome.RetryAfterSecs != 120 || len(report.Searches) != 1 ||
		report.Searches[0].Count != 2 || report.RequestCount != 1 || report.Requests[0].Status != 429 || upstream.hits.Load() != before+1 {
		t.Errorf("限流之后不再换写法 %s", mustJSONString(report))
	}
}

// plugin-validate 对着真的 plugin-host:好的脚本报出它导出了什么;语法错、顶层抛错、没导出 search、顶层死循环、顶层吃爆
// 内存各是什么错误代码;脚本顶层连网络的边都摸不到(没有 fetch、没有 ctx),上游一个请求都没收到;测完不留进程。
func TestPluginValidateAgainstTheRealPluginHost(t *testing.T) {
	binary, err := testbin.Build(t.TempDir(), "./cmd/plugin-host")
	if err != nil {
		t.Fatal(err)
	}
	upstream := newToolUpstream(t)
	root := t.TempDir()
	env := toolRealEnv(t, binary, filepath.Join(root, pluginsDirName))
	t.Cleanup(func() {
		out, _ := exec.Command("/usr/bin/pgrep", "-f", binary).Output()
		if left := strings.TrimSpace(string(out)); left != "" {
			t.Errorf("测完还留着 plugin-host 进程:%s", left)
		}
		if upstream.hits.Load() != 0 {
			t.Errorf("加载时不该有请求发出去:上游收到 %d 个", upstream.hits.Load())
		}
		if entries, _ := os.ReadDir(env.pluginsDir); len(entries) != 0 {
			t.Errorf("plugin-validate 不碰插件目录:%v", entries)
		}
	})
	reach := `const reach = [typeof fetch, typeof XMLHttpRequest, typeof require, typeof process].join();
if (reach !== "undefined,undefined,undefined,undefined") throw new Error("the sandboxed runtime exposes " + reach);
`
	for name, c := range map[string]struct{ body, want string }{
		"good":      {reach + toolRealBody(upstream.URL), "0 exports=search,getLyrics"},
		"searching": {`module.exports = { lyrics: { search: async () => [] } };`, "0 exports=search"},
		"syntax":    {`module.exports = { lyrics: { search( } };`, "1 load:SYNTAX_ERROR"},
		"throws":    {`throw new Error("no");`, "1 load:LOAD_FAILED"},
		"esm":       {`export default { lyrics: { async search() { return []; } } };`, "1 load:SYNTAX_ERROR"},
		"noexports": {`module.exports = { lyrics: { getLyrics: async () => ({}) } };`, "1 load:BAD_EXPORTS"},
		"spins":     {`for (;;) {}`, "1 load:load_failed#jsTime"},
		"hogs":      {`const big = "x".repeat(2 ** 30); module.exports = { lyrics: { search: async () => [big.length] } };`, "1 load:memory_exceeded"},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			path := filepath.Join(root, name+".js")
			fixture := pluginFixture{id: "org.example." + name, manifest: map[string]any{"hosts": []any{upstream.URL}}, body: c.body}
			if err := os.WriteFile(path, []byte(fixture.text()), 0o644); err != nil {
				t.Fatal(err)
			}
			report, code := pluginValidate(env, path, pluginValidateOptions{})
			got := strconv.Itoa(code) + " " + toolIssueCodes(report.Errors)
			if report.Load.Performed {
				got += "exports=" + strings.Join(report.Load.Exports, ",")
			}
			if got != c.want {
				t.Errorf("得到 %q,期望 %q;%s", got, c.want, mustJSONString(report.Errors))
			}
		})
	}
	// 装机和打包时拿来试包里那份 plugin-host 的示例脚本(lyrimuse/scripts/check-plugin-host.sh)。
	t.Run("packaging check", func(t *testing.T) {
		t.Parallel()
		path := filepath.Join(root, "packaging-check.js")
		if err := os.WriteFile(path, []byte(packagingCheckPlugin(t)), 0o644); err != nil {
			t.Fatal(err)
		}
		report, code := pluginValidate(env, path, pluginValidateOptions{})
		if code != 0 || !report.OK || !report.Load.Performed || !slices.Equal(report.Load.Exports, []string{"search"}) ||
			len(report.Errors) != 0 || len(report.Warnings) != 0 {
			t.Errorf("示例脚本该一条错误和警告都没有地加载成:%d %s", code, mustJSONString(report))
		}
	})
	// 仓库里的官方示例脚本(examples/lyric-plugins)。
	for name, text := range officialExamplePlugins(t) {
		t.Run("official example "+name, func(t *testing.T) {
			t.Parallel()
			path := filepath.Join(root, "example-"+name)
			if err := os.WriteFile(path, []byte(text), 0o644); err != nil {
				t.Fatal(err)
			}
			exports := []string{"search"}
			if name == "self-hosted.js" {
				exports = append(exports, "getLyrics")
			}
			report, code := pluginValidate(env, path, pluginValidateOptions{})
			if code != 0 || !report.OK || !report.Load.Performed || !slices.Equal(report.Load.Exports, exports) ||
				len(report.Errors) != 0 || len(report.Warnings) != 0 {
				t.Errorf("官方示例该一条错误和警告都没有地加载成:%d %s", code, mustJSONString(report))
			}
		})
	}
}
