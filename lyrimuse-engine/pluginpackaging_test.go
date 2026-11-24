package main

import (
	"os"
	"strings"
	"testing"
)

// packagingCheckPlugin 取出 lyrimuse/scripts/check-plugin-host.sh 里装机和打包时拿来试 plugin-host 的那份示例脚本。
func packagingCheckPlugin(t *testing.T) string {
	t.Helper()
	raw, err := os.ReadFile("../lyrimuse/scripts/check-plugin-host.sh")
	if err != nil {
		t.Fatal(err)
	}
	_, rest, found := strings.Cut(string(raw), "<<'PLUGIN'\n")
	text, _, closed := strings.Cut(rest, "\nPLUGIN\n")
	if !found || !closed {
		t.Fatal("check-plugin-host.sh 里找不到示例脚本那一段(<<'PLUGIN' … PLUGIN)")
	}
	return text + "\n"
}

// 装机和打包时拿来试 plugin-host 的示例脚本要过这一版引擎的清单校验、一条警告都没有:接口版本或清单规则换了,这里先红,
// 不等到打包那一步。它的名字和主机是保留给文档用的,不指向任何真实服务。
func TestPackagingCheckPluginPassesTheManifestRules(t *testing.T) {
	text := packagingCheckPlugin(t)
	manifest, warnings, err := parsePluginFile([]byte(text), pluginManifestOptions{HostVersion: "1.0.0"})
	if err != nil {
		t.Fatalf("示例脚本没过清单校验:%v", err)
	}
	if len(warnings) != 0 || len(pluginProvidesUnbacked(manifest, text)) != 0 {
		t.Errorf("示例脚本不该有警告:%+v %v", warnings, pluginProvidesUnbacked(manifest, text))
	}
	if manifest.APIVersion != pluginAPIVersion || !strings.HasPrefix(manifest.ID, "com.example.") {
		t.Errorf("示例脚本的清单:%+v", manifest)
	}
	for _, rule := range manifest.Hosts {
		if rule.Host != "example.com" && !strings.HasSuffix(rule.Host, ".example.com") {
			t.Errorf("示例脚本的主机只许是 example.com 下的:%q", rule.Host)
		}
	}
}

// 安装包里的 plugin-host 由 lyrimuse/build.sh 编:跟引擎同一个循环里按架构各编一份、注入同一个版本号、合并、放在引擎
// 旁边、用同一个签名身份签,不给 entitlements(带 App Sandbox 的 entitlement 时它自己套不上沙箱)。
func TestAppBuildScriptShipsThePluginHostNextToTheEngine(t *testing.T) {
	read := func(path string) string {
		t.Helper()
		raw, err := os.ReadFile(path)
		if err != nil {
			t.Fatal(err)
		}
		var code []string
		for _, line := range strings.Split(string(raw), "\n") {
			if !strings.HasPrefix(strings.TrimSpace(line), "#") {
				code = append(code, line)
			}
		}
		return strings.Join(code, "\n")
	}
	build := read("../lyrimuse/build.sh")
	const versionVar = "github.com/Yudaotor/lyrimuse/lyrimuse-engine/internal/pluginhost.version"
	for _, want := range []string{
		`PLUGIN_HOST_NAME="` + pluginHostBinaryName + `"`,
		`PLUGIN_HOST_VERSION_VAR="` + versionVar + `"`,
		`go build -trimpath -ldflags "-s -w -X $PLUGIN_HOST_VERSION_VAR=$APP_VERSION" -o "$host_out" ./cmd/plugin-host)`,
		`merge_slices "$FAT_DIR/$PLUGIN_HOST_NAME" "${PLUGIN_HOST_SLICES[@]}"`,
		`rm -f "$APP_DIR/Contents/Resources/$PLUGIN_HOST_NAME" cp "$FAT_DIR/$PLUGIN_HOST_NAME" "$APP_DIR/Contents/Resources/$PLUGIN_HOST_NAME" codesign --force --sign "$SIGN_ID" "$APP_DIR/Contents/Resources/$PLUGIN_HOST_NAME"`,
		`codesign -v "$APP_DIR/Contents/Resources/$PLUGIN_HOST_NAME"`,
		`./scripts/check-plugin-host.sh "$APP_DIR" || plugin_host_check=$?`,
	} {
		if !containsCode(build, want) {
			t.Errorf("lyrimuse/build.sh 里找不到:%s", want)
		}
	}
	if strings.Contains(build, "linkmode") || strings.Contains(build, "--entitlements") {
		t.Error("lyrimuse/build.sh 不带 -linkmode、不给任何可执行文件 entitlements")
	}
	if sign, outer := strings.Index(build, `codesign --force --sign "$SIGN_ID" "$APP_DIR/Contents/Resources/$PLUGIN_HOST_NAME"`),
		strings.Index(build, `codesign -s "$SIGN_ID" --force --identifier "$LABEL" "$APP_DIR"`); sign < 0 || outer < 0 || sign > outer {
		t.Error("plugin-host 要在最外层的包签名之前放进去、签好")
	}
	if engine := read("build.sh"); !containsCode(engine, `HOST_VERSION_VAR="`+versionVar+`"`) {
		t.Error("lyrimuse-engine/build.sh 注入 plugin-host 版本号的变量路径要跟 lyrimuse/build.sh 一样")
	}
	hostMain, err := os.ReadFile("internal/pluginhost/main.go")
	if err != nil || !containsCode(string(hostMain), `var version = "dev"`) {
		t.Errorf("注入的目标 internal/pluginhost.version 得是包级 var:%v", err)
	}
	pkg := read("../lyrimuse/package.sh")
	gate := read("../scripts/check-release-binaries.sh")
	if !strings.Contains(pkg, `"Resources/`+pluginHostBinaryName+`"`) || !containsCode(pkg, `./scripts/check-plugin-host.sh "$app"`) ||
		!strings.Contains(gate, `"Contents/Resources/`+pluginHostBinaryName+`"`) {
		t.Error("发版闸门:必备组件清单、起得来的实跑检查、最低系统版本检查都要带上 plugin-host")
	}
	check := read("../lyrimuse/scripts/check-plugin-host.sh")
	if !containsCode(check, `"$engine" plugin-validate "$work/check.js"`) || !containsCode(check, `grep -q '"performed": true' "$work/out.json"`) ||
		!strings.Contains(check, `LYRIMUSE_CONFIG_DIR="$work/data"`) {
		t.Error("check-plugin-host.sh:用包里的引擎、临时数据目录跑 plugin-validate,看加载真的做了")
	}
}
