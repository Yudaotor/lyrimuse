package main

import (
	"bytes"
	"crypto/ed25519"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"encoding/pem"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// 歌词源插件的更新签名:公钥和签名行怎么认、plugin-validate 怎么报、plugin-sign 怎么签。

// pluginTestSigningKey:由固定种子推出来的测试私钥(name 不同就是另一把)。
func pluginTestSigningKey(name string) ed25519.PrivateKey {
	seed := sha256.Sum256([]byte("lyrimuse plugin signature test key " + name))
	return ed25519.NewKeyFromSeed(seed[:])
}

func pluginTestPublicKey(key ed25519.PrivateKey) string {
	return base64.StdEncoding.EncodeToString(key.Public().(ed25519.PublicKey))
}

func TestPluginPublicKeyParsing(t *testing.T) {
	key := pluginTestSigningKey("a")
	text := pluginTestPublicKey(key)
	if got, ok := parsePluginPublicKey(text); !ok || !bytes.Equal(got, key.Public().(ed25519.PublicKey)) || len(text) != 44 {
		t.Fatalf("合规的公钥该认:%q %v", text, ok)
	}
	// 多余的位:最后一个字符换成同一组里编码不规范的写法。
	loose := text[:42] + string(rune(text[42]+1)) + "="
	urlSafe := base64.URLEncoding.EncodeToString(bytes.Repeat([]byte{0xfb, 0xff}, 16))
	for name, bad := range map[string]string{
		"空串": "", "短了": base64.StdEncoding.EncodeToString(make([]byte, 31)), "长了": base64.StdEncoding.EncodeToString(make([]byte, 33)),
		"没有填充": strings.TrimRight(text, "="), "带空白": text + "\n", "url 写法": urlSafe, "十六进制": strings.Repeat("ab", 32),
		"多余的位": loose,
	} {
		if _, ok := parsePluginPublicKey(bad); ok {
			t.Errorf("%s 不该认:%q", name, bad)
		}
	}
	if got := pluginKeyFingerprint(key.Public().(ed25519.PublicKey)); len(got) != 64 || got != strings.ToLower(got) {
		t.Errorf("指纹是 64 位小写十六进制:%q", got)
	}
}

func TestPluginSignatureSplit(t *testing.T) {
	key := pluginTestSigningKey("a")
	body := []byte("/* @lyrimuse-plugin {} */\nmodule.exports = {};\n")
	sig := ed25519.Sign(key, body)
	line := pluginSignaturePrefix + base64.StdEncoding.EncodeToString(sig)
	for name, c := range map[string]struct {
		text      string
		message   string
		signed    bool
		malformed bool
	}{
		"没有签名行":       {string(body), string(body), false, false},
		"签名行后带换行":     {string(body) + line + "\n", string(body), true, false},
		"签名行后不带换行":    {string(body) + line, string(body), true, false},
		"CRLF":        {string(body) + line + "\r\n", string(body), true, false},
		"签名行后面还有一行":   {string(body) + line + "\n// end\n", string(body) + line + "\n// end\n", false, false},
		"签名行后多一个空行":   {string(body) + line + "\n\n", string(body) + line + "\n\n", false, false},
		"签名行没顶着行首":    {string(body) + " " + line + "\n", string(body) + " " + line + "\n", false, false},
		"接在代码后面":      {"module.exports = {}; " + line + "\n", "module.exports = {}; " + line + "\n", false, false},
		"别的注释":        {string(body) + pluginSignatureMarker + "s are nice\n", string(body) + pluginSignatureMarker + "s are nice\n", false, false},
		"只有标记":        {string(body) + pluginSignatureMarker + "\n", string(body), false, true},
		"算法不认识":       {string(body) + pluginSignatureMarker + " rsa:" + base64.StdEncoding.EncodeToString(sig) + "\n", string(body), false, true},
		"base64 不对":   {string(body) + pluginSignaturePrefix + strings.Repeat("!", 88) + "\n", string(body), false, true},
		"签名短了":        {string(body) + pluginSignaturePrefix + base64.StdEncoding.EncodeToString(sig[:63]) + "\n", string(body), false, true},
		"签名后面带空格":     {string(body) + line + " \n", string(body), false, true},
		"整个文件只有签名行":   {line + "\n", "", true, false},
		"空文件":         {"", "", false, false},
		"被签的一段不以换行结尾": {"x" + "\n" + line, "x\n", true, false},
	} {
		message, signature, malformed := splitPluginSignature([]byte(c.text))
		if string(message) != c.message || (signature != nil) != c.signed || malformed != c.malformed {
			t.Errorf("%s:message=%q signed=%v malformed=%v", name, message, signature != nil, malformed)
		}
		if c.signed && !bytes.Equal(signature, sig) {
			t.Errorf("%s:签名没原样取出来", name)
		}
	}
}

func TestPluginSignatureState(t *testing.T) {
	key, other := pluginTestSigningKey("a"), pluginTestSigningKey("b")
	public := pluginTestPublicKey(key)
	body := []byte("/* @lyrimuse-plugin {} */\nmodule.exports = {};\n")
	signed := signPluginText(body, key)
	state := func(text []byte, publicKey string) string {
		s, detail := pluginSignatureState(text, publicKey)
		if (s == "" || s == pluginSignatureValid) != (detail == "") {
			t.Errorf("只有不对的状态带说明:%q %q", s, detail)
		}
		return s
	}
	tampered := bytes.Replace(signed, []byte("module.exports = {};"), []byte("module.exports = {x:1};"), 1)
	appended := append(bytes.Clone(body), []byte("more();\n")...)
	appended = append(appended, signed[len(body):]...)
	for name, c := range map[string]struct {
		text      []byte
		publicKey string
		want      string
	}{
		"没公钥没签名":   {body, "", ""},
		"签名对得上":    {signed, public, pluginSignatureValid},
		"正文被改过":    {tampered, public, pluginSignatureInvalid},
		"正文后面加了东西": {appended, public, pluginSignatureInvalid},
		"另一把钥签的":   {signPluginText(body, other), public, pluginSignatureInvalid},
		"有公钥没签名":   {body, public, pluginSignatureMissing},
		"有签名没公钥":   {signed, "", pluginSignatureUnused},
		"签名行写坏了":   {append(bytes.Clone(body), []byte(pluginSignaturePrefix+"AAAA\n")...), public, pluginSignatureInvalid},
		"坏签名行没公钥":  {append(bytes.Clone(body), []byte(pluginSignaturePrefix+"AAAA\n")...), "", pluginSignatureUnused},
		"公钥不是公钥":   {signed, "not-a-key", pluginSignatureInvalid},
	} {
		if got := state(c.text, c.publicKey); got != c.want {
			t.Errorf("%s:%q,期望 %q", name, got, c.want)
		}
	}
}

func TestPluginSignTextReplacesTheOldSignature(t *testing.T) {
	key, other := pluginTestSigningKey("a"), pluginTestSigningKey("b")
	body := []byte("line one\nline two")
	signed := signPluginText(body, key)
	if !bytes.HasPrefix(signed, []byte("line one\nline two\n"+pluginSignaturePrefix)) || !bytes.HasSuffix(signed, []byte("\n")) {
		t.Fatalf("被签的一段补上换行,签名行在最后:%q", signed)
	}
	if bytes.Count(signed, []byte(pluginSignatureMarker)) != 1 || string(body) != "line one\nline two" {
		t.Errorf("只有一行签名,传进来的那份不动:%q", signed)
	}
	if again := signPluginText(signed, key); !bytes.Equal(again, signed) {
		t.Errorf("再签一遍结果一样:\n%q\n%q", again, signed)
	}
	resigned := signPluginText(signed, other)
	if bytes.Count(resigned, []byte(pluginSignatureMarker)) != 1 || bytes.Equal(resigned, signed) {
		t.Errorf("换一把钥重签是换掉旧的那一行:%q", resigned)
	}
	if state, _ := pluginSignatureState(resigned, pluginTestPublicKey(other)); state != pluginSignatureValid {
		t.Errorf("重签之后对新钥是对的:%q", state)
	}
	broken := append([]byte("x\n"), []byte(pluginSignatureMarker+" ed25519:oops\n")...)
	if got := signPluginText(broken, key); bytes.Count(got, []byte(pluginSignatureMarker)) != 1 || !bytes.HasPrefix(got, []byte("x\n"+pluginSignaturePrefix)) {
		t.Errorf("写坏的旧签名行也换掉:%q", got)
	}
}

func TestPluginManifestPublicKeyRule(t *testing.T) {
	public := pluginTestPublicKey(pluginTestSigningKey("a"))
	parse := func(value any) (*pluginManifest, []pluginManifestWarning, error) {
		return parsePluginManifest(mustJSON(pluginFixtureManifest("org.example.signed", map[string]any{"publicKey": value})), pluginManifestOptions{})
	}
	if m, warnings, err := parse(public); err != nil || m.PublicKey != public || len(warnings) != 0 {
		t.Fatalf("合规的 publicKey:%v %+v", err, warnings)
	}
	if m, _, err := parse(nil); err != nil || m.PublicKey != "" {
		t.Errorf("没写 publicKey:%v", err)
	}
	if m, _, err := parse(""); err != nil || m.PublicKey != "" {
		t.Errorf("空串当没写:%v", err)
	}
	for name, bad := range map[string]any{"不是字符串": 7, "数组": []any{public}, "太短": "AAAA", "十六进制": strings.Repeat("ab", 32), "没有填充": strings.TrimRight(public, "=")} {
		_, _, err := parse(bad)
		var invalid *pluginManifestError
		if !errors.As(err, &invalid) || invalid.Rule != pluginManifestRulePublicKey || invalid.Field != "publicKey" {
			t.Errorf("%s 该按 public_key 拒:%v", name, err)
		}
	}
}

func TestPluginValidateReportsTheSignature(t *testing.T) {
	key, other := pluginTestSigningKey("a"), pluginTestSigningKey("b")
	public := pluginTestPublicKey(key)
	f := newToolFixture(t, sourceScript{})
	write := func(name string, text []byte) string {
		path := filepath.Join(f.root, name+".js")
		if err := os.WriteFile(path, text, 0o644); err != nil {
			t.Fatal(err)
		}
		return path
	}
	keyed := []byte(pluginFixture{id: "org.example.signed", manifest: map[string]any{"publicKey": public}}.text())
	plain := []byte(pluginFixture{id: "org.example.signed"}.text())
	for name, c := range map[string]struct {
		text      []byte
		signature string
		errors    string
		warnings  string
	}{
		"签名对得上":   {signPluginText(keyed, key), pluginSignatureValid, "", ""},
		"没签":      {keyed, pluginSignatureMissing, "signature:signature_missing", ""},
		"另一把钥签的":  {signPluginText(keyed, other), pluginSignatureInvalid, "signature:signature_invalid", ""},
		"签完又改了正文": {bytes.Replace(signPluginText(keyed, key), []byte("return []"), []byte("return [1]"), 1), pluginSignatureInvalid, "signature:signature_invalid", ""},
		"没公钥带签名":  {signPluginText(plain, key), pluginSignatureUnused, "", "signature:signature_unused"},
		"没公钥没签名":  {plain, "", "", ""},
	} {
		report, code := pluginValidate(f.env, write("case", c.text), pluginValidateOptions{NoLoad: true})
		if report.Signature != c.signature || toolIssueCodes(report.Errors) != c.errors || toolIssueCodes(report.Warnings) != c.warnings {
			t.Errorf("%s:signature=%q errors=%q warnings=%q", name, report.Signature, toolIssueCodes(report.Errors), toolIssueCodes(report.Warnings))
		}
		if wantOK := c.errors == ""; report.OK != wantOK || (code == pluginToolExitOK) != wantOK || (code == pluginToolExitRejected) == wantOK {
			t.Errorf("%s:ok=%v 退出码 %d", name, report.OK, code)
		}
		if report.Manifest == nil || report.SHA256 == "" {
			t.Errorf("%s:签名不对时清单和校验值照报", name)
		}
	}
	report, _ := pluginValidate(f.env, write("signed", signPluginText(keyed, key)), pluginValidateOptions{NoLoad: true})
	if report.Manifest.PublicKey != public || report.Manifest.PublicKeyFingerprint != pluginKeyFingerprint(key.Public().(ed25519.PublicKey)) {
		t.Errorf("清单里带公钥和指纹:%+v", report.Manifest)
	}
	if keys := jsonKeys(t, report); keys != "bytes,errors,load,manifest,ok,sha256,signature,warnings" {
		t.Errorf("输出的字段:%s", keys)
	}
	unsigned, _ := pluginValidate(f.env, write("plain", plain), pluginValidateOptions{NoLoad: true})
	if raw := string(mustJSON(unsigned)); strings.Contains(raw, "signature") || strings.Contains(raw, "publicKey") {
		t.Errorf("没公钥没签名时不带这几栏:%s", raw)
	}
	// 签名不对的不往下加载。
	if f.hosts.launched() != 0 {
		t.Errorf("这些用例都不该拉进程:%d", f.hosts.launched())
	}
	if report, code := pluginValidate(f.env, write("unsigned", keyed), pluginValidateOptions{}); code != pluginToolExitRejected || report.Load.Performed || f.hosts.launched() != 0 {
		t.Errorf("没签的带钥脚本不加载:%d %+v", code, report.Load)
	}
}

func TestPluginSignCommand(t *testing.T) {
	dir := t.TempDir()
	run := func(args ...string) (int, pluginSignReport, map[string]any) {
		var stdout, stderr bytes.Buffer
		code := runPluginSignCLI(args, &stdout, &stderr)
		var report pluginSignReport
		var raw map[string]any
		if err := json.Unmarshal(stdout.Bytes(), &report); err != nil || json.Unmarshal(stdout.Bytes(), &raw) != nil {
			t.Fatalf("%v:stdout 不是一份 JSON:%v\n%s", args, err, stdout.String())
		}
		return code, report, raw
	}
	keyPath := filepath.Join(dir, "source.key")
	code, made, _ := run("--new-key", keyPath)
	info, err := os.Stat(keyPath)
	if code != pluginToolExitOK || !made.OK || err != nil || info.Mode().Perm() != 0o600 || made.File != keyPath || len(made.Fingerprint) != 64 {
		t.Fatalf("生成密钥:%d %+v %v", code, made, err)
	}
	if _, ok := parsePluginPublicKey(made.PublicKey); !ok {
		t.Fatalf("输出的公钥就是清单要写的写法:%q", made.PublicKey)
	}
	pemText, _ := os.ReadFile(keyPath)
	if !strings.HasPrefix(string(pemText), "-----BEGIN PRIVATE KEY-----\n") {
		t.Errorf("密钥文件是 PKCS#8 的 PEM:%q", pemText[:min(len(pemText), 40)])
	}
	if code, again, _ := run("--new-key", keyPath); code != pluginToolExitToolError || again.OK || toolIssueCodes(again.Errors) != "signature:key_file" {
		t.Errorf("已有的密钥文件不覆盖:%d %s", code, toolIssueCodes(again.Errors))
	}
	if after, _ := os.ReadFile(keyPath); !bytes.Equal(after, pemText) {
		t.Error("没覆盖成的那一次不动原文件")
	}

	script := filepath.Join(dir, "source.js")
	writeScript := func(manifest map[string]any) []byte {
		text := []byte(pluginFixture{id: "org.example.cli-signed", manifest: manifest}.text())
		if err := os.WriteFile(script, text, 0o644); err != nil {
			t.Fatal(err)
		}
		return text
	}
	// 清单还没写公钥:不签,报出要写的那一行。
	unkeyed := writeScript(nil)
	code, report, _ := run("--key", keyPath, script)
	if code != pluginToolExitRejected || report.OK || toolIssueCodes(report.Errors) != "signature:public_key_mismatch" ||
		!strings.Contains(report.Errors[0].Detail, `"publicKey": "`+made.PublicKey+`"`) || report.PublicKey != made.PublicKey {
		t.Errorf("清单没写公钥:%d %+v", code, report)
	}
	if after, _ := os.ReadFile(script); !bytes.Equal(after, unkeyed) {
		t.Error("没签成时不动脚本")
	}
	// 清单写的是别人的公钥:同样不签。
	writeScript(map[string]any{"publicKey": pluginTestPublicKey(pluginTestSigningKey("b"))})
	if code, report, _ := run("--key", keyPath, script); code != pluginToolExitRejected || toolIssueCodes(report.Errors) != "signature:public_key_mismatch" {
		t.Errorf("清单的公钥不是这把钥的:%d %s", code, toolIssueCodes(report.Errors))
	}
	// 写对了:签名写回原文件,plugin-validate 认。
	keyed := writeScript(map[string]any{"publicKey": made.PublicKey})
	code, report, raw := run("--key", keyPath, script)
	signed, _ := os.ReadFile(script)
	digest := sha256.Sum256(signed)
	if code != pluginToolExitOK || !report.OK || report.File != script || report.Bytes != len(signed) || report.SHA256 != hex.EncodeToString(digest[:]) {
		t.Fatalf("签名:%d %+v", code, report)
	}
	if got := jsonKeys(t, raw); got != "bytes,errors,file,fingerprint,ok,publicKey,sha256" {
		t.Errorf("输出的字段:%s", got)
	}
	if !bytes.HasPrefix(signed, keyed) || bytes.Count(signed, []byte(pluginSignatureMarker)) != 1 {
		t.Errorf("签好的文件是原文加一行签名:%q", signed[len(keyed):])
	}
	if state, _ := pluginSignatureState(signed, made.PublicKey); state != pluginSignatureValid {
		t.Errorf("签好的文件验得过:%q", state)
	}
	if info, _ := os.Stat(script); info.Mode().Perm() != 0o644 {
		t.Errorf("签好的脚本权限 %v", info.Mode().Perm())
	}
	// 再签一遍、签到别处:内容一样,原文件不动。
	out := filepath.Join(dir, "dist.js")
	if code, report, _ := run("--key", keyPath, "--out", out, script); code != pluginToolExitOK || report.File != out {
		t.Errorf("--out:%d %+v", code, report)
	}
	if copyText, _ := os.ReadFile(out); !bytes.Equal(copyText, signed) {
		t.Error("再签一遍结果一样")
	}
	if after, _ := os.ReadFile(script); !bytes.Equal(after, signed) {
		t.Error("--out 时不动原文件")
	}
	// 签完会超过大小上限的不签,原文件不动。
	big := filepath.Join(dir, "big.js")
	bigText := []byte(pluginFixture{id: "org.example.cli-signed", manifest: map[string]any{"publicKey": made.PublicKey},
		body: "// " + strings.Repeat("x", pluginFileMaxBytes)}.text())
	bigText = append(bigText[:pluginFileMaxBytes-1], '\n')
	if err := os.WriteFile(big, bigText, 0o644); err != nil {
		t.Fatal(err)
	}
	if code, report, _ := run("--key", keyPath, big); code != pluginToolExitRejected || report.OK || toolIssueCodes(report.Errors) != "manifest:file_size" {
		t.Errorf("签完超过上限:%d %s", code, toolIssueCodes(report.Errors))
	}
	if after, _ := os.ReadFile(big); !bytes.Equal(after, bigText) {
		t.Error("签完超过上限时不动原文件")
	}
	// 用法、密钥文件、脚本的各种不对。
	notKey := filepath.Join(dir, "not.key")
	_ = os.WriteFile(notKey, []byte("hello"), 0o600)
	// 里面是这把私钥、PEM 的类型却不是 PRIVATE KEY 的文件。
	wrongType := filepath.Join(dir, "wrong-type.key")
	block, _ := pem.Decode(pemText)
	_ = os.WriteFile(wrongType, pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: block.Bytes}), 0o600)
	notScript := filepath.Join(dir, "not.js")
	_ = os.WriteFile(notScript, []byte("module.exports = {};\n"), 0o644)
	for name, c := range map[string]struct {
		args  []string
		code  int
		issue string
	}{
		"没有参数":        {nil, pluginToolExitToolError, "usage:usage"},
		"只有脚本":        {[]string{script}, pluginToolExitToolError, "usage:usage"},
		"两个脚本":        {[]string{"--key", keyPath, script, script}, pluginToolExitToolError, "usage:usage"},
		"新密钥又带脚本":     {[]string{"--new-key", filepath.Join(dir, "x.key"), script}, pluginToolExitToolError, "usage:usage"},
		"新密钥又带 --key": {[]string{"--new-key", filepath.Join(dir, "y.key"), "--key", keyPath}, pluginToolExitToolError, "usage:usage"},
		"不认识的开关":      {[]string{"--key", keyPath, script, "--force"}, pluginToolExitToolError, "usage:usage"},
		"密钥文件不存在":     {[]string{"--key", filepath.Join(dir, "none.key"), script}, pluginToolExitToolError, "signature:key_file"},
		"密钥文件不是密钥":    {[]string{"--key", notKey, script}, pluginToolExitToolError, "signature:key_file"},
		"PEM 的类型不对":   {[]string{"--key", wrongType, script}, pluginToolExitToolError, "signature:key_file"},
		"脚本不存在":       {[]string{"--key", keyPath, filepath.Join(dir, "none.js")}, pluginToolExitToolError, "file:unreadable"},
		"脚本没有清单":      {[]string{"--key", keyPath, notScript}, pluginToolExitRejected, "manifest:header"},
	} {
		if code, report, _ := run(c.args...); code != c.code || report.OK || toolIssueCodes(report.Errors) != c.issue {
			t.Errorf("%s:%d %s", name, code, toolIssueCodes(report.Errors))
		}
	}
	for _, leftover := range []string{"x.key", "y.key"} {
		if _, err := os.Stat(filepath.Join(dir, leftover)); err == nil {
			t.Errorf("用法不对时不生成密钥:%s", leftover)
		}
	}
}

// testdata/pluginsignature/signed.js 是给 App 一侧(Core LyricPluginSignature,selftest lyric-plugin-signing 组)对拍用的
// 一份签好的脚本:由固定种子的测试密钥签出,这里核它没走样、引擎认它。LYRIMUSE_WRITE_PLUGIN_SIGNATURE_FIXTURE=1 重写。
func TestPluginSignatureFixtureIsCurrent(t *testing.T) {
	key := pluginTestSigningKey("fixture")
	manifest := `{"id":"com.example.signed-fixture","name":"Signed Fixture","version":"1.0.0","apiVersion":"0.1",` +
		`"hosts":["lyrics.example.com"],"provides":["line"],"publicKey":"` + pluginTestPublicKey(key) + `"}`
	want := signPluginText([]byte(pluginManifestMarker+"\n"+manifest+"\n*/\nmodule.exports = { lyrics: { async search() { return []; } } };\n"), key)
	path := filepath.Join("testdata", "pluginsignature", "signed.js")
	if os.Getenv("LYRIMUSE_WRITE_PLUGIN_SIGNATURE_FIXTURE") == "1" {
		if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, want, 0o644); err != nil {
			t.Fatal(err)
		}
	}
	got, err := os.ReadFile(path)
	if err != nil || !bytes.Equal(got, want) {
		t.Fatalf("对拍用的签名样本走样了(%v);确认是有意改了格式后带 LYRIMUSE_WRITE_PLUGIN_SIGNATURE_FIXTURE=1 重写,并同步 Core 那一侧", err)
	}
	m, warnings, err := parsePluginFile(got, pluginManifestOptions{})
	if err != nil || len(warnings) != 0 {
		t.Fatalf("样本的清单:%v %+v", err, warnings)
	}
	if state, _ := pluginSignatureState(got, m.PublicKey); state != pluginSignatureValid {
		t.Errorf("样本的签名:%q", state)
	}
}
