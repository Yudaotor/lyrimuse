package main

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"testing/synctest"
	"time"
)

// folderTreeName:folderTree 造的文件夹的名字。核对「位置没有漏出去」时找它。
const folderTreeName = "picked-lyrics-folder"

// folderTree 在一个临时目录里摆出一棵文件树:files 的键是相对路径(以 `/` 结尾的是空文件夹),值是文件内容。
func folderTree(t *testing.T, files map[string]string) string {
	t.Helper()
	root := filepath.Join(t.TempDir(), folderTreeName)
	if err := os.MkdirAll(root, 0o755); err != nil {
		t.Fatal(err)
	}
	for name, content := range files {
		path := filepath.Join(root, filepath.FromSlash(name))
		if strings.HasSuffix(name, "/") {
			if err := os.MkdirAll(path, 0o755); err != nil {
				t.Fatal(err)
			}
			continue
		}
		if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(content), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	return root
}

// folderOf:清单声明了文件夹、用户选的是 path 的那个插件的文件夹。
func folderOf(t *testing.T, path string) *pluginFolder {
	t.Helper()
	m := rpcTestManifest(t, map[string]any{"folder": map[string]any{}})
	return newPluginFolder(m, &pluginUserSettings{Folder: path})
}

// folderRel:从文件夹 from 里指到 target 的相对路径(造相对目标的符号链接用)。
func folderRel(t *testing.T, from, target string) string {
	t.Helper()
	rel, err := filepath.Rel(from, target)
	if err != nil {
		t.Fatal(err)
	}
	return rel
}

func folderNames(entries []pluginFolderEntry) []string {
	names := []string{}
	for _, e := range entries {
		names = append(names, e.Name)
	}
	return names
}

func folderReason(fault *pluginWireError) string {
	if fault == nil {
		return ""
	}
	reason, _ := fault.Data["reason"].(string)
	return fmt.Sprintf("%d %s", fault.Code, reason)
}

// host/folder.* 的三种拒绝各是哪个原因,哪几种算「用户还没配置好」:清单没声明是 folderNotDeclared,不算,脚本没接住时
// 按脚本出错记;声明了没选是 folderNotSet、选的打不开是 folderUnavailable,都算,脚本没接住时按要先配置记。
func TestPluginHostFolderRefusalReasonsAndSetup(t *testing.T) {
	uncaught := &pluginIncomingError{code: rpcPluginError, pluginCode: pluginCodeScriptError}
	for _, c := range []struct {
		name, reason, status, fault string
		folder                      *pluginFolder
		unconfigured                bool
	}{
		{name: "清单没声明", folder: newPluginFolder(rpcTestManifest(t, nil), &pluginUserSettings{Folder: t.TempDir()}),
			reason: pluginFolderDeniedNotDeclared, status: taskPluginError, fault: taskFaultScript},
		{name: "清单没声明(没有文件夹这一份)", reason: pluginFolderDeniedNotDeclared, status: taskPluginError, fault: taskFaultScript},
		{name: "声明了没选", folder: folderOf(t, ""), reason: pluginFolderDeniedNotSet, unconfigured: true, status: taskNeedsSetup},
		{name: "选的不在了", folder: folderOf(t, filepath.Join(t.TempDir(), "gone")), reason: pluginFolderDeniedUnavailable, unconfigured: true,
			status: taskNeedsSetup},
	} {
		for _, method := range []string{"host/folder.list", "host/folder.read"} {
			client := &pluginRPCClient{services: pluginHostServices{Folder: c.folder}}
			serve, fault := client.hostFolder(method, map[string]json.RawMessage{"name": json.RawMessage(`"a.lrc"`)})
			if fault != nil {
				t.Fatalf("%s %s:%s", c.name, method, folderReason(fault))
			}
			hr := &pluginHostRequest{call: &pluginCall{}}
			reply := serve(context.Background(), hr)
			if got := folderReason(reply.fault); got != fmt.Sprintf("%d %s", rpcDenied, c.reason) {
				t.Errorf("%s %s:原因该是 %s,得到 %s", c.name, method, c.reason, got)
			}
			if hr.call.unconfigured != c.unconfigured {
				t.Errorf("%s %s:算不算用户还没配置好 = %t,该是 %t", c.name, method, hr.call.unconfigured, c.unconfigured)
			}
			if got := pluginCallFailure(uncaught, nil, hr.call.unconfigured); got.Status != c.status || got.Fault != c.fault {
				t.Errorf("%s %s:脚本没接住时该记 %s(fault %q),得到 %+v", c.name, method, c.status, c.fault, got)
			}
		}
	}
	// 没声明的那一种到不了引擎:plugin-host 自己拒,用的得是同一个词。
	if !containsCode(readSource(t, "internal/pluginhost/prelude.js"), `data: { reason: "`+pluginFolderDeniedNotDeclared+`" }`) {
		t.Errorf("prelude.js 的 folderRequest 没用 %s 拒", pluginFolderDeniedNotDeclared)
	}
	for _, reason := range []string{pluginFolderDeniedNotDeclared, pluginFolderDeniedNotSet, pluginFolderDeniedUnavailable, pluginFolderDeniedName} {
		if fault := pluginFolderDenied(reason); fault.Code != rpcDenied || fault.Message == "" {
			t.Errorf("%s:拒绝要带说明:%+v", reason, fault)
		}
	}
}

// 清单 folder 的校验:一个对象,description 可省,required 是布尔值;别的写法拒。
func TestPluginManifestFolder(t *testing.T) {
	if m := rpcTestManifest(t, nil); m.Folder != nil {
		t.Errorf("没写 folder:%+v", m.Folder)
	}
	if m := rpcTestManifest(t, map[string]any{"folder": nil}); m.Folder != nil {
		t.Errorf("folder 写成 null 当没写:%+v", m.Folder)
	}
	if m := rpcTestManifest(t, map[string]any{"folder": map[string]any{}}); m.Folder == nil || *m.Folder != (pluginFolderDecl{}) {
		t.Errorf("空对象:要一个文件夹、不是必须:%+v", m.Folder)
	}
	m := rpcTestManifest(t, map[string]any{"folder": map[string]any{"description": "  Where your .lrc files are  ", "required": true, "x-extra": 1}})
	if m.Folder == nil || *m.Folder != (pluginFolderDecl{Description: "Where your .lrc files are", Required: true}) {
		t.Errorf("解析出的 folder:%+v", m.Folder)
	}
	for name, folder := range map[string]any{
		"是 true":            true,
		"是字符串":              "/Users/someone/Music",
		"是数组":               []any{},
		"description 不是字符串": map[string]any{"description": 7},
		"description 太长":    map[string]any{"description": strings.Repeat("x", pluginSettingDescriptionMaxRunes+1)},
		"description 带换行":   map[string]any{"description": "a\nb"},
		"required 不是布尔值":    map[string]any{"required": "yes"},
	} {
		_, _, err := parsePluginManifest(patchedManifest(t, map[string]any{"folder": folder}), pluginManifestOptions{})
		rejected, _ := err.(*pluginManifestError)
		if rejected == nil || rejected.Rule != pluginManifestRuleFolder {
			t.Errorf("%s:该按 folder 这条规则拒,得到 %v", name, err)
		}
	}
	if !slices.Contains(pluginManifestFields, "folder") {
		t.Error("folder 该在认的字段里")
	}
}

// 把关:清单要一个文件夹,用户确认时它还不要(meta.json 没有 folder 这个对象),不加载;反过来、两边一样都照常。
func TestInstalledPluginFolderMustBeConfirmed(t *testing.T) {
	root := t.TempDir()
	declared := map[string]any{"folder": map[string]any{"required": true}}
	for name, tc := range map[string]struct {
		manifest map[string]any
		meta     any
		want     string
	}{
		"确认过":          {declared, map[string]any{"required": true}, ""},
		"确认的是空对象":      {declared, map[string]any{}, ""},
		"meta 没记":      {declared, nil, pluginNotLoadedWiderFolder},
		"清单不要、meta 记着": {nil, map[string]any{}, ""},
		"两边都没有":        {nil, nil, ""},
	} {
		id := fmt.Sprintf("org.example.f%d", len(name))
		f := pluginFixture{id: id, manifest: tc.manifest, meta: map[string]any{"folder": tc.meta}}
		f.install(t, root, id)
		if got := inspectInstalledPlugin(root, id); got.Reason != tc.want {
			t.Errorf("%s:原因 %q(%s),期望 %q", name, got.Reason, got.Detail, tc.want)
		}
	}
	id := "org.example.badfolder"
	for _, raw := range []string{`"yes"`, `true`, `[]`} {
		f := pluginFixture{id: id, meta: map[string]any{"folder": json.RawMessage(raw)}}
		f.install(t, root, id)
		if got := inspectInstalledPlugin(root, id); got.Reason != pluginNotLoadedMetaInvalid {
			t.Errorf("meta.json 的 folder 是 %s 该是 meta_invalid,得到 %q", raw, got.Reason)
		}
	}
}

// settings.json 的 folder:字符串才认;太长的、不是字符串的当没选。清单没声明文件夹时用户设置里的路径不看。
func TestPluginUserSettingsFolder(t *testing.T) {
	parse := func(raw string) string {
		t.Helper()
		settings, err := parsePluginUserSettings([]byte(raw))
		if err != nil {
			t.Fatalf("%s:%v", raw, err)
		}
		return settings.Folder
	}
	if got := parse(`{"version":1,"folder":"/Users/someone/Lyrics"}`); got != "/Users/someone/Lyrics" {
		t.Errorf("读出的文件夹:%q", got)
	}
	if got := parse(`{"version":1,"values":{}}`); got != "" {
		t.Errorf("没写:%q", got)
	}
	if got := parse(`{"version":1,"folder":["/a"]}`); got != "" {
		t.Errorf("不是字符串:%q", got)
	}
	if got := parse(`{"version":1,"folder":"/` + strings.Repeat("x", pluginSettingsFolderMaxBytes) + `"}`); got != "" {
		t.Errorf("太长的路径不认:%d 字节", len(got))
	}
	undeclared := newPluginFolder(rpcTestManifest(t, nil), &pluginUserSettings{Folder: t.TempDir()})
	if undeclared.declares() || undeclared.path != "" || undeclared.state() != "" || undeclared.missing() {
		t.Errorf("清单没声明文件夹:%+v", undeclared)
	}
	if _, _, fault := undeclared.list(context.Background()); folderReason(fault) != "-32803 folderNotDeclared" {
		t.Errorf("清单没声明却来列:%s", folderReason(fault))
	}
	if _, _, fault := undeclared.read("a.lrc"); folderReason(fault) != "-32803 folderNotDeclared" {
		t.Errorf("清单没声明却来读:%s", folderReason(fault))
	}
	optional := folderOf(t, "")
	if !optional.declares() || optional.missing() || optional.state() != pluginFolderStateNotSet {
		t.Errorf("声明了、不是必须、没选:missing=%t state=%q", optional.missing(), optional.state())
	}
	required := newPluginFolder(rpcTestManifest(t, map[string]any{"folder": map[string]any{"required": true}}), nil)
	if !required.missing() {
		t.Error("必须有文件夹、没选:该算没配置好")
	}
	required = newPluginFolder(rpcTestManifest(t, map[string]any{"folder": map[string]any{"required": true}}), &pluginUserSettings{Folder: "/somewhere"})
	if required.missing() {
		t.Error("选了就不算没配置好(打不打得开另说)")
	}
}

// 名字的写法:相对路径、`/` 分段、最多三段、每段不以点开头、扩展名只认三种(不分大小写)。
func TestPluginFolderNames(t *testing.T) {
	for _, name := range []string{
		"a.lrc", "A.LRC", "song.ttml", "notes.TxT", "周杰伦 - 晴天.lrc", "sub/a.lrc", "sub/deep/a.lrc", "a.b.lrc", "with space/a b.txt",
	} {
		if !pluginFolderNameOK(name) {
			t.Errorf("%q 该许", name)
		}
	}
	for _, name := range []string{
		"", "a", "a.mp3", "a.lrc.bak", "a.json", "lrc", ".lrc", ".hidden.lrc", "sub/.hidden.lrc", ".git/a.lrc",
		"../a.lrc", "sub/../a.lrc", "./a.lrc", "sub/./a.lrc", "/a.lrc", "/etc/hosts.txt", "sub//a.lrc", "sub/a.lrc/", "a.lrc/",
		"a/b/c/d.lrc", `sub\a.lrc`, `..\a.lrc`, "a\x00.lrc", "a\n.lrc", "a.lrc\x00", "\xff.lrc",
		strings.Repeat("x", pluginFolderMaxNameBytes) + ".lrc",
	} {
		if pluginFolderNameOK(name) {
			t.Errorf("%q 不该许", name)
		}
	}
}

// 列出:只交三种扩展名的普通文件;隐藏的、别的扩展名、符号链接、叫 x.lrc 的文件夹不交;最多进两层子文件夹;符号链接
// 指的文件夹不进;交的只有相对名字,没有这个文件夹在哪。
func TestPluginFolderListsOnlyLyricFiles(t *testing.T) {
	outside := folderTree(t, map[string]string{"secret.lrc": "outside", "more/far.lrc": "outside"})
	root := folderTree(t, map[string]string{
		"b.lrc": "[00:01.00]b", "A.TTML": "<tt/>", "c.txt": "plain", "song.mp3": "x", "notes.json": "{}", "noext": "x",
		".hidden.lrc": "x", ".git/config.txt": "x", "Zed/z.lrc": "z", "sub/a.lrc": "sub a", "sub/cover.jpg": "x",
		"sub/deep/y.lrc": "y", "sub/deep/deeper/z.lrc": "too deep", "folder.lrc/": "", "empty/": "",
	})
	for link, target := range map[string]string{
		"out.lrc": filepath.Join(outside, "secret.lrc"), "linked": filepath.Join(outside, "more"),
		"inner.lrc": "b.lrc", "sub/sibling.lrc": filepath.Join("..", "b.lrc"), "alias": "sub", "sub/up.lrc": folderRel(t, filepath.Join(root, "sub"), filepath.Join(outside, "secret.lrc")),
		"rel-out": folderRel(t, root, filepath.Join(outside, "more")),
	} {
		if err := os.Symlink(target, filepath.Join(root, filepath.FromSlash(link))); err != nil {
			t.Fatal(err)
		}
	}
	f := folderOf(t, root)
	entries, truncated, fault := f.list(context.Background())
	if fault != nil || truncated {
		t.Fatalf("列出:%v truncated=%t", fault, truncated)
	}
	want := []string{"A.TTML", "b.lrc", "c.txt", "Zed/z.lrc", "sub/a.lrc", "sub/deep/y.lrc"}
	if got := folderNames(entries); !slices.Equal(got, want) {
		t.Errorf("列出的名字:\n%v\n期望\n%v", got, want)
	}
	raw := string(mustJSON(entries))
	if strings.Contains(raw, root) || strings.Contains(raw, folderTreeName) || strings.Contains(raw, outside) {
		t.Errorf("列出的内容里不该有文件夹的位置:%s", raw)
	}
	for _, e := range entries {
		if e.Name == "b.lrc" && (e.Size != int64(len("[00:01.00]b")) || e.ModifiedMs < time.Now().Add(-time.Hour).UnixMilli()) {
			t.Errorf("大小和修改时刻:%+v", e)
		}
	}
	if f.state() != pluginFolderStateOK {
		t.Errorf("列得出来,状态该是 ok:%q", f.state())
	}
	// 用户选的那个路径本身是符号链接:照它指的文件夹读。
	link := filepath.Join(t.TempDir(), "picked")
	if err := os.Symlink(root, link); err != nil {
		t.Fatal(err)
	}
	if entries, _, fault := folderOf(t, link).list(context.Background()); fault != nil || len(entries) != len(want) {
		t.Errorf("选的路径是符号链接:%v %v", folderNames(entries), fault)
	}
}

// 上限:交满条数就停、truncated 为 true;看满目录项数也停。
func TestPluginFolderListLimits(t *testing.T) {
	files := map[string]string{}
	for i := range 12 {
		files[fmt.Sprintf("%02d.lrc", i)] = "x"
		files[fmt.Sprintf("noise-%02d.mp3", i)] = "x"
	}
	files["sub/late.lrc"] = "x"
	f := folderOf(t, folderTree(t, files))
	if entries, truncated, _ := f.list(context.Background()); len(entries) != 13 || truncated {
		t.Fatalf("没到上限:%d 条 truncated=%t", len(entries), truncated)
	}
	f.maxEntries = 5
	entries, truncated, fault := f.list(context.Background())
	if fault != nil || !truncated || !slices.Equal(folderNames(entries), []string{"00.lrc", "01.lrc", "02.lrc", "03.lrc", "04.lrc"}) {
		t.Errorf("条数上限 5:%v truncated=%t %v", folderNames(entries), truncated, fault)
	}
	f.maxEntries, f.maxScan = pluginFolderMaxEntries, 10
	entries, truncated, fault = f.list(context.Background())
	if fault != nil || !truncated || len(entries) > 10 {
		t.Errorf("看满 10 个目录项该停:%d 条 truncated=%t %v", len(entries), truncated, fault)
	}
	if slices.Contains(folderNames(entries), "sub/late.lrc") {
		t.Error("看满了就不再往子文件夹里走")
	}
	f.maxScan = 25
	if entries, truncated, _ = f.list(context.Background()); len(entries) != 12 || !truncated {
		t.Errorf("根目录正好看满(25 项),子文件夹里的那一项没看到:%d 条 truncated=%t", len(entries), truncated)
	}
	f.maxScan = 26
	if entries, truncated, _ = f.list(context.Background()); len(entries) != 13 || truncated {
		t.Errorf("26 项正好看完:%d 条 truncated=%t", len(entries), truncated)
	}
	cancelled, cancel := context.WithCancel(context.Background())
	cancel()
	f.maxScan = pluginFolderMaxScan
	if entries, _, _ = f.list(cancelled); slices.Contains(folderNames(entries), "sub/late.lrc") {
		t.Error("调用被取消后不再往子文件夹里走")
	}
	if pluginFolderMaxDepth != 3 || pluginFolderMaxEntries != 2000 || pluginFolderMaxFileBytes != 2<<20 || pluginFolderMaxRequestsPerCall != 32 {
		t.Error("上限变了:协议文档和编写说明里写着这几个数,一起改")
	}
}

// 读取:交文本;老编码、UTF-16 转成 UTF-8,开头的 BOM 去掉;没有的文件 found 为 false;名字不合写法、文件太大各有各的
// 错误;符号链接(文件、路径中间的文件夹)不读;错误说明里没有路径。
func TestPluginFolderRead(t *testing.T) {
	outside := folderTree(t, map[string]string{"secret.lrc": "outside secret", "more/far.lrc": "far"})
	utf16le := []byte{0xFF, 0xFE, '[', 0, '0', 0, ']', 0, 0x60, 0x4F, 0x7D, 0x59, 0, 0}
	utf16be := []byte{0xFE, 0xFF, 0, 'h', 0, 'i'}
	root := folderTree(t, map[string]string{
		"a.lrc": "[00:01.00]hello\r\n[00:02.00]world", "bom.lrc": "\xef\xbb\xbf[00:01.00]bom", "le.lrc": string(utf16le), "be.txt": string(utf16be),
		"gbk.lrc": "[00:01.00]\xc4\xe3\xba\xc3", "sub/deep/y.TTML": "<tt>y</tt>", "big.txt": strings.Repeat("x", 64), "edge.txt": strings.Repeat("y", 48),
		"data.json": "{}", "folder.lrc/": "", ".hidden.lrc": "hidden", "sub/deep/deeper/z.lrc": "too deep",
	})
	for link, target := range map[string]string{
		"out.lrc": filepath.Join(outside, "secret.lrc"), "linked": filepath.Join(outside, "more"), "inner.lrc": "a.lrc",
		"alias": "sub", "json.lrc": "data.json", "rel-out.lrc": folderRel(t, root, filepath.Join(outside, "secret.lrc")),
		"rel-linked": folderRel(t, root, filepath.Join(outside, "more")),
	} {
		if err := os.Symlink(target, filepath.Join(root, link)); err != nil {
			t.Fatal(err)
		}
	}
	f := folderOf(t, root)
	f.maxFileBytes = 48
	for name, want := range map[string]string{
		"a.lrc": "[00:01.00]hello\r\n[00:02.00]world", "bom.lrc": "[00:01.00]bom", "le.lrc": "[0]你好", "be.txt": "hi", "gbk.lrc": "[00:01.00]你好",
		"sub/deep/y.TTML": "<tt>y</tt>", "edge.txt": strings.Repeat("y", 48),
	} {
		if text, found, fault := f.read(name); fault != nil || !found || text != want {
			t.Errorf("读 %s:%q found=%t %s,期望 %q", name, text, found, folderReason(fault), want)
		}
	}
	for _, name := range []string{"nothing.lrc", "sub/nothing.lrc", "nodir/a.lrc", "folder.lrc", "out.lrc", "linked/far.lrc", "inner.lrc", "alias/deep/y.TTML", "json.lrc", "rel-out.lrc", "rel-linked/far.lrc", "a.LRC.txt"} {
		if text, found, fault := f.read(name); fault != nil || found || text != "" {
			t.Errorf("读 %s:该是没有这个文件,得到 %q found=%t %s", name, text, found, folderReason(fault))
		}
	}
	for _, name := range []string{"../" + filepath.Base(outside) + "/secret.lrc", filepath.Join(outside, "secret.lrc"), "data.json", ".hidden.lrc", "sub/deep/deeper/z.lrc", "sub/../a.lrc", ""} {
		text, found, fault := f.read(name)
		if folderReason(fault) != "-32803 nameNotAllowed" || found || text != "" {
			t.Errorf("读 %q:该是 nameNotAllowed,得到 %q found=%t %s", name, text, found, folderReason(fault))
		}
		if fault != nil && (strings.Contains(fault.Message, root) || strings.Contains(fault.Message, outside)) {
			t.Errorf("错误说明里不该有路径:%s", fault.Message)
		}
	}
	text, found, fault := f.read("big.txt")
	if fault == nil || fault.Code != rpcResourceExhausted || fault.Data["limit"] != "fileBytes" || found || text != "" {
		t.Errorf("超过大小上限:%q found=%t %v", text, found, fault)
	}
}

// 文件夹打不开:没选、不在了、被移走、不是文件夹、相对路径、不许选的位置,各自的错误;状态跟着变并通知;说明里没有路径。
func TestPluginFolderUnavailable(t *testing.T) {
	home := t.TempDir()
	saved := pluginFolderHomeDir
	pluginFolderHomeDir = func() string { return home }
	t.Cleanup(func() { pluginFolderHomeDir = saved })
	data := filepath.Join(t.TempDir(), "elsewhere", "data")
	t.Setenv("LYRIMUSE_CONFIG_DIR", data)
	for _, dir := range []string{filepath.Join(data, "plugins", "org.example.x"), filepath.Join(home, "Music", "Lyrics")} {
		if err := os.MkdirAll(dir, 0o755); err != nil {
			t.Fatal(err)
		}
	}
	if _, _, fault := folderOf(t, "").list(context.Background()); folderReason(fault) != "-32803 folderNotSet" {
		t.Errorf("没选:%s", folderReason(fault))
	}
	if _, _, fault := folderOf(t, "").read("a.lrc"); folderReason(fault) != "-32803 folderNotSet" {
		t.Errorf("没选时读:%s", folderReason(fault))
	}
	file := filepath.Join(t.TempDir(), "file.lrc")
	if err := os.WriteFile(file, []byte("x"), 0o644); err != nil {
		t.Fatal(err)
	}
	unreadable := filepath.Join(t.TempDir(), "locked")
	if err := os.Mkdir(unreadable, 0o000); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.Chmod(unreadable, 0o755) })
	realHome, err := filepath.EvalSymlinks(home)
	if err != nil {
		t.Fatal(err)
	}
	for name, path := range map[string]string{
		"数据卷前缀下的家目录": pluginFolderDataVolume + realHome, "数据卷本身": pluginFolderDataVolume,
		"不在了": filepath.Join(t.TempDir(), "gone"), "是个文件": file, "相对路径": "Music/Lyrics", "相对路径(当前目录下真有)": "testdata", "没权限": unreadable,
		"文件系统的根": "/", "家目录": home, "家目录的上一级": filepath.Dir(home), "数据目录": data, "数据目录里面": filepath.Join(data, "plugins"),
		"数据目录的上一级": filepath.Dir(data),
	} {
		f := folderOf(t, path)
		_, _, fault := f.list(context.Background())
		if folderReason(fault) != "-32803 folderUnavailable" {
			t.Errorf("%s:列出该是 folderUnavailable,得到 %s", name, folderReason(fault))
		}
		if _, _, fault := f.read("a.lrc"); folderReason(fault) != "-32803 folderUnavailable" {
			t.Errorf("%s:读取该是 folderUnavailable,得到 %s", name, folderReason(fault))
		}
		if fault != nil && path != "/" && strings.Contains(fault.Message, path) {
			t.Errorf("%s:错误说明里不该有路径:%s", name, fault.Message)
		}
		if f.state() != pluginFolderStateUnavailable {
			t.Errorf("%s:状态该是 unavailable:%q", name, f.state())
		}
	}
	// 家目录下面的文件夹照常能用。
	if _, _, fault := folderOf(t, filepath.Join(home, "Music", "Lyrics")).list(context.Background()); fault != nil {
		t.Errorf("家目录下面的文件夹该能用:%s", folderReason(fault))
	}
	if _, _, fault := folderOf(t, pluginFolderDataVolume+filepath.Join(realHome, "Music", "Lyrics")).list(context.Background()); fault != nil {
		t.Errorf("数据卷前缀下、家目录下面的文件夹该能用:%s", folderReason(fault))
	}
	// 移走再放回来:状态跟着变,每变一次通知一次。
	root := folderTree(t, map[string]string{"a.lrc": "x"})
	moved := root + "-moved"
	f := folderOf(t, root)
	changes := 0
	f.onChange = func() { changes++ }
	f.probe()
	if f.state() != pluginFolderStateOK || changes != 0 {
		t.Fatalf("打得开:%q,通知了 %d 次", f.state(), changes)
	}
	if err := os.Rename(root, moved); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.RemoveAll(moved) })
	if _, _, fault := f.read("a.lrc"); folderReason(fault) != "-32803 folderUnavailable" || f.state() != pluginFolderStateUnavailable || changes != 1 {
		t.Errorf("移走之后:%s %q,通知了 %d 次", folderReason(fault), f.state(), changes)
	}
	f.probe()
	if changes != 1 {
		t.Errorf("状态没变不该再通知:%d 次", changes)
	}
	if err := os.Rename(moved, root); err != nil {
		t.Fatal(err)
	}
	if text, found, fault := f.read("a.lrc"); fault != nil || !found || text != "x" || f.state() != pluginFolderStateOK || changes != 2 {
		t.Errorf("放回来之后:%q %t %s %q,通知了 %d 次", text, found, folderReason(fault), f.state(), changes)
	}
	none := folderOf(t, "")
	none.onChange = func() { t.Error("没选文件夹时试开不该通知") }
	none.probe()
}

// 协议这一层:清单声明了文件夹握手才报 host.folder、才应这两个请求;参数形状;一次调用里的请求数上限;发给 plugin-host
// 的报文里没有文件夹的位置。
func TestPluginRPCFolder(t *testing.T) {
	root := folderTree(t, map[string]string{"a.lrc": "[00:01.00]hello", "sub/b.txt": "plain"})
	synctest.Test(t, func(t *testing.T) {
		m := rpcTestManifest(t, map[string]any{"folder": map[string]any{}})
		p := newRPCPeer(t)
		var hello map[string]any
		p.onHello = func(request map[string]any) { hello = request }
		c := p.startClient(m, pluginHostServices{Folder: newPluginFolder(m, &pluginUserSettings{Folder: root})}, pluginEngineLimits{}, nil)
		offered := hello["params"].(map[string]any)["capabilities"].(map[string]any)["host"].(map[string]any)
		if offered["folder"] == nil || offered["settings"] != nil {
			t.Errorf("清单声明了文件夹、没声明设置项:握手该只多报 host.folder:%v", offered)
		}
		done, request := p.searchAsync(c, context.Background(), c.beginTask(time.Now().Add(time.Hour), false), twoStageTrack{})
		call := rpcCallID(request)
		listed := p.ask("host/folder.list", map[string]any{"call": call})
		result, _ := listed["result"].(map[string]any)
		entries, _ := result["entries"].([]any)
		if len(entries) != 2 || result["truncated"] != false {
			t.Fatalf("folder.list:%v", listed)
		}
		first, _ := entries[0].(map[string]any)
		if first["name"] != "a.lrc" || first["size"] != float64(15) || first["modifiedMs"] == nil || len(first) != 3 {
			t.Errorf("一条的形状:%v", first)
		}
		if got := string(mustJSON(p.ask("host/folder.read", map[string]any{"call": call, "name": "sub/b.txt"})["result"])); got != `{"found":true,"text":"plain"}` {
			t.Errorf("folder.read:%s", got)
		}
		if got := string(mustJSON(p.ask("host/folder.read", map[string]any{"call": call, "name": "nothing.lrc"})["result"])); got != `{"found":false}` {
			t.Errorf("没有的文件:%s", got)
		}
		if code, data := rpcErrorOf(p.ask("host/folder.read", map[string]any{"call": call, "name": "../a.lrc"})); code != rpcDenied || data["reason"] != pluginFolderDeniedName {
			t.Errorf("出文件夹的名字:%d %v", code, data)
		}
		for name, params := range map[string]map[string]any{"没有 name": {"call": call}, "name 是数字": {"call": call, "name": 7}} {
			if code, data := rpcErrorOf(p.ask("host/folder.read", params)); code != rpcInvalidParams || data["reason"] != nil {
				t.Errorf("%s:该回不带 reason 的 -32602,得到 %d %v", name, code, data)
			}
		}
		if code, data := rpcErrorOf(p.ask("host/folder.list", map[string]any{"call": "no-such-call"})); code != rpcInvalidParams || data["reason"] != "unknownCall" {
			t.Errorf("不在途的 call 该回 unknownCall:%d %v", code, data)
		}
		// 这次调用到这里发了 4 个文件夹请求(形状不对的、不在途的不算)。再发到第 32 个都应,第 33 个起回 -32802。
		for i := 5; i <= pluginFolderMaxRequestsPerCall+2; i++ {
			msg := p.ask("host/folder.read", map[string]any{"call": call, "name": "a.lrc"})
			code, data := rpcErrorOf(msg)
			switch over := i > pluginFolderMaxRequestsPerCall; {
			case !over && msg["result"] == nil:
				t.Fatalf("第 %d 个该照常应:%v", i, msg)
			case over && (code != rpcResourceExhausted || data["limit"] != "folderRequestsPerCall"):
				t.Fatalf("第 %d 个该回 folderRequestsPerCall:%v", i, msg)
			}
		}
		p.reply(request, map[string]any{"items": []any{}})
		<-done
		// 下一次调用从头数。
		done, request = p.searchAsync(c, context.Background(), c.beginTask(time.Now().Add(time.Hour), false), twoStageTrack{})
		if msg := p.ask("host/folder.list", map[string]any{"call": rpcCallID(request)}); msg["result"] == nil {
			t.Errorf("新的一次调用该从头数:%v", msg)
		}
		p.reply(request, map[string]any{"items": []any{}})
		<-done
		for _, line := range p.received() {
			if strings.Contains(line, root) || strings.Contains(line, folderTreeName) {
				t.Errorf("发往 plugin-host 的报文里不许有文件夹的位置:%s", line)
			}
		}
	})
	synctest.Test(t, func(t *testing.T) {
		p := newRPCPeer(t)
		var hello map[string]any
		p.onHello = func(request map[string]any) { hello = request }
		m := rpcTestManifest(t, nil)
		c := p.startClient(m, pluginHostServices{Folder: newPluginFolder(m, &pluginUserSettings{Folder: root})}, pluginEngineLimits{}, nil)
		offered := hello["params"].(map[string]any)["capabilities"].(map[string]any)["host"].(map[string]any)
		if _, has := offered["folder"]; has {
			t.Errorf("清单没声明文件夹,握手不该报 host.folder:%v", offered)
		}
		done, request := p.searchAsync(c, context.Background(), c.beginTask(time.Now().Add(time.Hour), false), twoStageTrack{})
		for _, method := range []string{"host/folder.list", "host/folder.read"} {
			if code, _ := rpcErrorOf(p.ask(method, map[string]any{"call": rpcCallID(request), "name": "a.lrc"})); code != rpcMethodNotFound {
				t.Errorf("%s:没报能力的方法该回 -32601,得到 %d", method, code)
			}
		}
		p.reply(request, map[string]any{"items": []any{}})
		<-done
	})
}

// 脚本没接住「文件夹没选 / 打不开」的错误:这次调用按要先配置记;名字写错是脚本自己的事,照旧算脚本出错。
func TestPluginCallThatFailsWithoutAFolderNeedsSetup(t *testing.T) {
	root := folderTree(t, map[string]string{"a.lrc": "x"})
	synctest.Test(t, func(t *testing.T) {
		m := rpcTestManifest(t, map[string]any{"folder": map[string]any{}})
		ask := func(path, method string, params map[string]any, wantReason string) *StageError {
			p := newRPCPeer(t)
			c := p.startClient(m, pluginHostServices{Folder: newPluginFolder(m, &pluginUserSettings{Folder: path})}, pluginEngineLimits{}, nil)
			done, request := p.searchAsync(c, context.Background(), c.beginTask(time.Now().Add(time.Hour), false), twoStageTrack{})
			params["call"] = rpcCallID(request)
			if code, data := rpcErrorOf(p.ask(method, params)); code != rpcDenied || data["reason"] != wantReason {
				t.Fatalf("%s:该被拒(%s),得到 %d %v", method, wantReason, code, data)
			}
			p.fail(request, rpcPluginError, map[string]any{"code": pluginCodeScriptError})
			return <-done
		}
		if got := ask("", "host/folder.list", map[string]any{}, pluginFolderDeniedNotSet); got == nil || got.Status != taskNeedsSetup {
			t.Errorf("文件夹没选、脚本没接住:该是 NEEDS_SETUP,得到 %+v", got)
		}
		if got := ask(root+"-gone", "host/folder.read", map[string]any{"name": "a.lrc"}, pluginFolderDeniedUnavailable); got == nil || got.Status != taskNeedsSetup {
			t.Errorf("文件夹打不开、脚本没接住:该是 NEEDS_SETUP,得到 %+v", got)
		}
		if got := ask(root, "host/folder.read", map[string]any{"name": "../a.lrc"}, pluginFolderDeniedName); got == nil || got.Status != taskPluginError {
			t.Errorf("名字写错是脚本的事:该是 PLUGIN_ERROR,得到 %+v", got)
		}
	})
}

// 总管:文件夹照插件目录里的 settings.json 接上;必须有文件夹、没选时来源不接任务,状态文件报 not_set;用户选了这个插件
// 换一份登记、状态 ok;文件夹被移走,试开之后状态文件报 unavailable。状态文件里不带路径。
func TestLyricPluginsFollowFolder(t *testing.T) {
	root := folderTree(t, map[string]string{"a.lrc": "x"})
	synctest.Test(t, func(t *testing.T) {
		calls := 0
		mp := newManagedPlugins(t, sourceScript{call: func(p *rpcPeer, request map[string]any) {
			calls++
			p.reply(request, map[string]any{"items": []any{}})
		}})
		id := "org.example.local-files"
		pluginFixture{id: id, manifest: map[string]any{"folder": map[string]any{"required": true}}, meta: map[string]any{"folder": map[string]any{"required": true}}}.install(t, mp.root, id)
		pluginFixture{id: "org.example.plain"}.install(t, mp.root, "org.example.plain")
		mp.switchOn(id, "org.example.plain")
		mp.manager.reconcile()
		synctest.Wait()
		entry := mp.entry(id)
		if entry.State != "loaded" || entry.Folder != pluginFolderStateNotSet || entry.NeedsSetup != nil {
			t.Fatalf("必须有文件夹、没选:该加载着、状态 not_set:%+v", entry)
		}
		if plain := mp.entry("org.example.plain"); plain.Folder != "" {
			t.Errorf("没声明文件夹的插件不该有 folder:%+v", plain)
		}
		askPlugin(pluginSourcePrefix + id)
		if calls != 0 {
			t.Errorf("没选文件夹的来源不接任务:调了 %d 次", calls)
		}
		if provider := mp.manager.loaded[id].provider.(*twoStageProvider); provider.DiagnosedFailure() != twoStageFailureNeedsSetup {
			t.Errorf("原因代码该是 plugin_needs_setup:%q", provider.DiagnosedFailure())
		}
		before := mp.manager.loaded[id]
		path := filepath.Join(mp.root, id, pluginSettingsFileName)
		if err := os.WriteFile(path, mustJSON(map[string]any{"version": 1, "folder": root}), 0o644); err != nil {
			t.Fatal(err)
		}
		mp.manager.reconcile()
		synctest.Wait()
		mp.manager.publishStatus()
		after := mp.manager.loaded[id]
		if after == before || mp.entry(id).Folder != pluginFolderStateOK {
			t.Fatalf("用户选了文件夹:该换一份登记、状态 ok:%+v", mp.entry(id))
		}
		askPlugin(pluginSourcePrefix + id)
		if calls == 0 {
			t.Error("选了文件夹之后该照常问到脚本")
		}
		if err := os.Rename(root, root+"-moved"); err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { _ = os.RemoveAll(root + "-moved") })
		select {
		case <-mp.manager.dirty:
		default:
		}
		after.folder.probe()
		select {
		case <-mp.manager.dirty:
		default:
			t.Error("文件夹的状态变了,该通知总管重写状态文件")
		}
		mp.manager.publishStatus()
		if got := mp.entry(id).Folder; got != pluginFolderStateUnavailable {
			t.Errorf("文件夹被移走:状态该是 unavailable:%q", got)
		}
		raw, _ := os.ReadFile(mp.manager.statusPath)
		if strings.Contains(string(raw), root) || strings.Contains(string(raw), folderTreeName) {
			t.Errorf("状态文件里不该有文件夹的位置:%s", raw)
		}
		for _, line := range mp.logs() {
			if strings.Contains(line, root) {
				t.Errorf("日志里不该有文件夹的位置:%s", line)
			}
		}
	})
}

// plugin-test:已装的插件用它选的文件夹,--folder 给的盖在上面;给的是文件时只有 --folder;工具拉起的来源封装接上文件夹。
func TestPluginTestTargetFolder(t *testing.T) {
	m := rpcTestManifest(t, map[string]any{"folder": map[string]any{"required": true}})
	installed := &pluginTestTarget{manifest: m, installed: true}
	installed.configure(pluginToolEnv{}, &pluginUserSettings{Folder: "/stored"}, nil)
	if installed.folder.path != "/stored" || installed.folder.missing() {
		t.Errorf("已装的插件用它选的:%q", installed.folder.path)
	}
	installed.configure(pluginToolEnv{folderPath: "/given"}, &pluginUserSettings{Folder: "/stored"}, nil)
	if installed.folder.path != "/given" {
		t.Errorf("--folder 给的该盖在上面:%q", installed.folder.path)
	}
	file := &pluginTestTarget{manifest: m}
	file.configure(pluginToolEnv{}, nil, nil)
	if !file.folder.missing() {
		t.Error("给的是文件、没给 --folder、清单说必须有:该算没配置好")
	}
	host := newPluginToolHost(pluginToolEnv{}, "/fake/host", m, "", pluginHostServices{Folder: installed.folder})
	if host.source.services.Folder != installed.folder {
		t.Error("plugin-test 拉起的来源封装没接上文件夹")
	}
	cli, err := os.ReadFile("plugintestcli.go")
	if err != nil {
		t.Fatal(err)
	}
	if !containsCode(string(cli), `cfg.NeedsSetup = func() bool { return len(target.settings.missing()) > 0 || target.folder.missing() }`) {
		t.Error("plugin-test 的预检该连文件夹一起看")
	}
}
