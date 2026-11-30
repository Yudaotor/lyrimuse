package main

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"regexp"
	"strings"
	"time"
)

// `lyrimuse-engine plugin-validate [--no-load] [--source-url <地址>] <文件>`:安装一个歌词源插件之前核对它。
//
//   - 清单:parsePluginFile 的全部校验(apiVersion、minLyrimuse、hosts 的写法、limits 的范围、rounds、requery、externalIds、peerIds、settings、folder……)。
//   - provides 跟脚本对一遍:清单声明了、脚本里却找不到对应字段名的,给警告(判不准就不报)。
//   - 签名:清单有 publicKey 时,文件末尾的签名行要对得上(pluginsignature.go);没有 publicKey 却带着签名行的给警告。
//   - 在 plugin-host 里加载一次(--no-load 时不做):握手、复核沙箱、plugin/load,确认导出了 lyrics.search。加载时脚本
//     拿不到 ctx,发不了请求;引擎这头仍然接的是一律拒绝的网络出口和用完就丢的存储,不读不写插件目录。
//
// stdout 是一份 JSON(pluginValidateReport),给 App 的添加面板;日志在 stderr。退出码见 pluginToolExit*。见 09 章决策 412。

// pluginValidateWarnProvides:清单 provides 里声明了、脚本里找不到对应字段名的一项。
const pluginValidateWarnProvides = "provides_unbacked"

// pluginValidateReport 是 plugin-validate 的输出。
type pluginValidateReport struct {
	// OK:没有错误(警告不算)。--no-load 时只说明静态核对过了。
	OK bool `json:"ok"`
	// SHA256 / Bytes:文件全文的 sha256(十六进制小写)和字节数;文件读不了时没有。
	SHA256 string `json:"sha256,omitempty"`
	Bytes  int    `json:"bytes"`
	// Manifest:校验过的清单;清单没过时没有。
	Manifest *pluginManifestReport `json:"manifest,omitempty"`
	// Signature:签名状态(pluginSignature*);清单没有 publicKey、文件也没有签名行时没有这一项。
	Signature string            `json:"signature,omitempty"`
	Load      pluginLoadReport  `json:"load"`
	Errors    []pluginToolIssue `json:"errors"`
	Warnings  []pluginToolIssue `json:"warnings"`
}

// pluginLoadReport:在 plugin-host 里加载的结果。
type pluginLoadReport struct {
	// Performed:真的拉起 plugin-host 加载过、而且加载成了。
	Performed bool `json:"performed"`
	// Exports:lyrics 下导出了哪些函数("search",或者再加 "getLyrics")。
	Exports []string `json:"exports,omitempty"`
}

// pluginManifestReport 是输出里的清单:清单的各项,加上解析出来、添加面板要显示的几样。
type pluginManifestReport struct {
	ID          string `json:"id"`
	Name        string `json:"name"`
	Version     string `json:"version"`
	APIVersion  string `json:"apiVersion"`
	MinLyrimuse string `json:"minLyrimuse,omitempty"`
	Author      string `json:"author,omitempty"`
	Homepage    string `json:"homepage,omitempty"`
	Description string `json:"description,omitempty"`
	// Hosts:清单里 hosts 的原样写法(meta.json 的 hosts 照它写);HostRules:逐条解析出来的样子。
	Hosts     []string               `json:"hosts"`
	HostRules []pluginHostRuleReport `json:"hostRules"`
	Provides  []string               `json:"provides"`
	// Rounds:"all" 或 "onDemand";Requery:"host" 或 "self"。
	Rounds  string `json:"rounds"`
	Requery string `json:"requery"`
	// ExternalIDs:它声明要用的平台曲目编号的键,只留引擎认识的。
	ExternalIDs []string `json:"externalIds"`
	// PeerIDs:它声明要用的、别的来源找到的平台曲目编号的键,只留引擎认识的。
	PeerIDs []string           `json:"peerIds"`
	Limits  pluginLimitsReport `json:"limits"`
	// RaisedLimits:比默认值高的那几项限额的名字。
	RaisedLimits []string           `json:"raisedLimits"`
	Probe        *pluginProbeReport `json:"probe,omitempty"`
	UpdateURL    string             `json:"updateURL,omitempty"`
	// PublicKey:清单的 publicKey;PublicKeyFingerprint:它的 sha256(十六进制)。清单没写时都没有。
	PublicKey            string `json:"publicKey,omitempty"`
	PublicKeyFingerprint string `json:"publicKeyFingerprint,omitempty"`
	// Settings:它声明要用户填的设置项,按清单里写的先后(meta.json 的 settings 照它写)。
	Settings []pluginSettingReport `json:"settings"`
	// Folder:它声明要用户选一个文件夹时有这一栏(meta.json 的 folder 照它有没有写)。
	Folder *pluginFolderReport `json:"folder,omitempty"`
}

type pluginFolderReport struct {
	Description string `json:"description,omitempty"`
	Required    bool   `json:"required"`
}

type pluginSettingReport struct {
	Name string `json:"name"`
	// Type:"text" 或 "secret"。
	Type        string `json:"type"`
	Label       string `json:"label"`
	Description string `json:"description,omitempty"`
	Placeholder string `json:"placeholder,omitempty"`
	Required    bool   `json:"required"`
}

type pluginHostRuleReport struct {
	// Scheme:"https" 或 "http"(明文)。
	Scheme string `json:"scheme"`
	Host   string `json:"host"`
	Port   int    `json:"port"`
	// Wildcard:认 host 恰好多一层的子域;Private:本机 / 内网主机。
	Wildcard bool `json:"wildcard"`
	Private  bool `json:"private"`
}

type pluginLimitsReport struct {
	MaxResponseBytes   int     `json:"maxResponseBytes"`
	MaxRequestsPerCall int     `json:"maxRequestsPerCall"`
	FetchTop           int     `json:"fetchTop"`
	RatePerSec         float64 `json:"ratePerSec"`
}

type pluginProbeReport struct {
	Title        string  `json:"title"`
	Artist       string  `json:"artist"`
	Album        string  `json:"album,omitempty"`
	DurationSecs float64 `json:"durationSecs,omitempty"`
}

func newPluginManifestReport(m *pluginManifest) *pluginManifestReport {
	r := &pluginManifestReport{
		ID: m.ID, Name: m.Name, Version: m.Version, APIVersion: m.APIVersion, MinLyrimuse: m.MinLyrimuse,
		Author: m.Author, Homepage: m.Homepage, Description: m.Description,
		Hosts: []string{}, HostRules: []pluginHostRuleReport{}, Provides: append([]string{}, m.Provides...),
		Rounds: "all", Requery: "host", ExternalIDs: append([]string{}, m.ExternalIDs...), PeerIDs: append([]string{}, m.PeerIDs...),
		Limits: pluginLimitsReport{
			MaxResponseBytes: m.Limits.MaxResponseBytes, MaxRequestsPerCall: m.Limits.MaxRequestsPerCall,
			FetchTop: m.Limits.FetchTop, RatePerSec: m.Limits.RatePerSec,
		},
		RaisedLimits: []string{}, UpdateURL: m.UpdateURL, PublicKey: m.PublicKey, Settings: []pluginSettingReport{},
	}
	if key, ok := parsePluginPublicKey(m.PublicKey); ok {
		r.PublicKeyFingerprint = pluginKeyFingerprint(key)
	}
	if m.Folder != nil {
		r.Folder = &pluginFolderReport{Description: m.Folder.Description, Required: m.Folder.Required}
	}
	for _, decl := range m.Settings {
		r.Settings = append(r.Settings, pluginSettingReport{
			Name: decl.Name, Type: decl.Type, Label: decl.Label, Description: decl.Description, Placeholder: decl.Placeholder, Required: decl.Required,
		})
	}
	var raw struct {
		Hosts []string `json:"hosts"`
	}
	if json.Unmarshal(m.Raw, &raw) == nil {
		r.Hosts = append(r.Hosts, raw.Hosts...)
	}
	for _, rule := range m.Hosts {
		r.HostRules = append(r.HostRules, pluginHostRuleReport{Scheme: rule.Scheme, Host: rule.Host, Port: rule.Port, Wildcard: rule.Wildcard, Private: rule.Private})
	}
	if m.OnDemand {
		r.Rounds = "onDemand"
	}
	if m.SelfRequery {
		r.Requery = "self"
	}
	if m.Limits.MaxResponseBytes > pluginDefaultMaxResponseBytes {
		r.RaisedLimits = append(r.RaisedLimits, "maxResponseBytes")
	}
	if m.Limits.MaxRequestsPerCall > pluginDefaultMaxRequestsPerCall {
		r.RaisedLimits = append(r.RaisedLimits, "maxRequestsPerCall")
	}
	if m.Limits.FetchTop > pluginDefaultFetchTop {
		r.RaisedLimits = append(r.RaisedLimits, "fetchTop")
	}
	if m.Probe != nil {
		r.Probe = &pluginProbeReport{Title: m.Probe.Title, Artist: m.Probe.Artist, Album: m.Probe.Album, DurationSecs: m.Probe.DurationSecs}
	}
	return r
}

// pluginManifestIssue:清单没过校验时输出里的那条错误。
func pluginManifestIssue(err error) pluginToolIssue {
	var invalid *pluginManifestError
	if errors.As(err, &invalid) {
		return pluginToolIssue{Stage: pluginToolStageManifest, Code: invalid.Rule, Field: invalid.Field, Detail: invalid.Detail}
	}
	return pluginToolIssue{Stage: pluginToolStageManifest, Code: pluginManifestRuleJSON, Detail: err.Error()}
}

func pluginManifestWarnings(warnings []pluginManifestWarning) []pluginToolIssue {
	out := []pluginToolIssue{}
	for _, w := range warnings {
		out = append(out, pluginToolIssue{Stage: pluginToolStageManifest, Code: w.Rule, Field: w.Field, Detail: w.Detail})
	}
	return out
}

// pluginProvidesFields:清单 provides 的一项对应歌词结果里的哪些字段名,脚本里出现其中一个就算有着落。逐字歌词同时
// 也是逐行的;background、duet 可能只在 TTML 文本里,不判。
var pluginProvidesFields = map[string][]string{
	"word":         {"words"},
	"line":         {"lines", "words"},
	"plain":        {"plain"},
	"translation":  {"translation"},
	"romanization": {"romanization"},
	"instrumental": {"instrumental"},
	"songwriters":  {"songwriters"},
}

// pluginResultFieldRe:脚本自己在拼歌词结果的迹象(出现了三种正文的字段名之一)。
var pluginResultFieldRe = regexp.MustCompile(`\b(?:words|lines|plain)\b`)

// pluginProvidesUnbacked:清单 provides 里声明了、脚本正文(清单注释之后)里却找不到对应字段名的那几项。只是静态地找
// 字样,所以保守:脚本里一个正文的字段名都没出现时(多半是把上游的 JSON 原样交回来)判不了,一项都不报。
func pluginProvidesUnbacked(m *pluginManifest, text string) []string {
	body := text
	if i := strings.Index(text, pluginManifestMarker); i >= 0 {
		if end := strings.Index(text[i:], "*/"); end >= 0 {
			body = text[i+end+2:]
		}
	}
	if !pluginResultFieldRe.MatchString(body) {
		return nil
	}
	var missing []string
	for _, what := range m.Provides {
		fields, checked := pluginProvidesFields[what]
		if !checked {
			continue
		}
		found := false
		for _, field := range fields {
			found = found || regexp.MustCompile(`\b`+field+`\b`).MatchString(body)
		}
		if !found {
			missing = append(missing, what)
		}
	}
	return missing
}

// pluginNoNetwork 是一律拒绝的网络出口:plugin-validate 加载插件时接的是它。
type pluginNoNetwork struct{}

func (pluginNoNetwork) Do(context.Context, *pluginHTTPRequest) (*pluginHTTPResponse, error) {
	return nil, errPluginAddressNotAllowed
}

func (pluginNoNetwork) Admit(time.Time, bool, time.Duration) (time.Duration, *pluginThrottledError) {
	return 0, &pluginThrottledError{Reason: pluginThrottleCooldown, RetryAfter: time.Hour}
}

func (pluginNoNetwork) Observe(time.Time, int, http.Header) {}

func (pluginNoNetwork) Cooldown(time.Time, time.Duration) {}

// pluginValidateServices:plugin-validate 加载插件时给它的能力:没有网络,存储只在内存里、用完就丢。
func pluginValidateServices() pluginHostServices {
	return pluginHostServices{HTTP: pluginNoNetwork{}, Gate: pluginNoNetwork{}, Storage: newPluginMemoryStorage()}
}

// pluginValidateOptions 是 plugin-validate 的开关。
type pluginValidateOptions struct {
	// NoLoad:只做静态核对,不拉 plugin-host。
	NoLoad bool
	// SourceURL:这个文件是从哪个地址下载的。是 https 地址时,它的主机可以当清单 updateURL 的主机。
	SourceURL string
}

// pluginValidate 核对 path 这个插件文件,返回报告和退出码。
func pluginValidate(env pluginToolEnv, path string, opts pluginValidateOptions) (pluginValidateReport, int) {
	report := pluginValidateReport{Errors: []pluginToolIssue{}, Warnings: []pluginToolIssue{}}
	fail := func(issue pluginToolIssue) (pluginValidateReport, int) {
		report.Errors = append(report.Errors, issue)
		return report, pluginToolExit(report.Errors)
	}
	text, err := readPluginFile(path, pluginFileMaxBytes)
	if errors.Is(err, errPluginFileTooLarge) {
		return fail(pluginToolIssue{Stage: pluginToolStageManifest, Code: pluginManifestRuleFileSize, Detail: fmt.Sprintf("plugin file is larger than %d bytes", pluginFileMaxBytes)})
	}
	if err != nil {
		return fail(pluginToolIssue{Stage: pluginToolStageFile, Code: pluginNotLoadedUnreadable, Detail: err.Error(), tool: true})
	}
	digest := sha256.Sum256(text)
	report.SHA256, report.Bytes = hex.EncodeToString(digest[:]), len(text)
	parseOpts := pluginManifestOptions{HostVersion: clientVersion}
	if source, err := url.Parse(opts.SourceURL); err == nil && source.Scheme == "https" {
		parseOpts.InstallHost = source.Hostname()
	}
	manifest, warnings, err := parsePluginFile(text, parseOpts)
	if err != nil {
		return fail(pluginManifestIssue(err))
	}
	report.Manifest, report.Warnings = newPluginManifestReport(manifest), pluginManifestWarnings(warnings)
	for _, what := range pluginProvidesUnbacked(manifest, string(text)) {
		report.Warnings = append(report.Warnings, pluginToolIssue{
			Stage: pluginToolStageManifest, Code: pluginValidateWarnProvides, Field: "provides",
			Detail: fmt.Sprintf("%q is declared, but the script never mentions %s", what, strings.Join(pluginProvidesFields[what], " or ")),
		})
	}
	state, detail := pluginSignatureState(text, manifest.PublicKey)
	report.Signature = state
	switch state {
	case pluginSignatureMissing:
		return fail(pluginToolIssue{Stage: pluginToolStageSignature, Code: pluginSignatureCodeMissing, Detail: detail})
	case pluginSignatureInvalid:
		return fail(pluginToolIssue{Stage: pluginToolStageSignature, Code: pluginSignatureCodeInvalid, Detail: detail})
	case pluginSignatureUnused:
		report.Warnings = append(report.Warnings, pluginToolIssue{Stage: pluginToolStageSignature, Code: pluginSignatureCodeUnused, Detail: detail})
	}
	if opts.NoLoad {
		report.OK = true
		return report, pluginToolExitOK
	}
	hostPath, err := env.hostPath()
	if err != nil {
		return fail(pluginToolIssue{Stage: pluginToolStageHost, Code: pluginToolCodeHostUnavailable, Detail: err.Error(), tool: true})
	}
	host := newPluginToolHost(env, hostPath, manifest, string(text), pluginValidateServices())
	defer host.close()
	client, issue := host.start(context.Background())
	if issue != nil {
		return fail(*issue)
	}
	report.Load = pluginLoadReport{Performed: true, Exports: []string{"search"}}
	if client.exportsGetLyrics() {
		report.Load.Exports = append(report.Load.Exports, "getLyrics")
	}
	report.OK = true
	return report, pluginToolExitOK
}

// writePluginToolReport 把报告写成缩进的 JSON。尖括号、& 原样写。
func writePluginToolReport(w io.Writer, report any) {
	enc := json.NewEncoder(w)
	enc.SetEscapeHTML(false)
	enc.SetIndent("", "  ")
	_ = enc.Encode(report)
}

func runPluginValidateCLI(args []string, stdout, stderr io.Writer) int {
	fs := flag.NewFlagSet("plugin-validate", flag.ContinueOnError)
	fs.SetOutput(stderr)
	var opts pluginValidateOptions
	fs.BoolVar(&opts.NoLoad, "no-load", false, "只做静态核对,不拉起 plugin-host 加载脚本")
	fs.StringVar(&opts.SourceURL, "source-url", "", "这个文件是从哪个地址下载的(https 地址的主机可以当清单 updateURL 的主机)")
	files, err := pluginToolArgs(fs, args)
	if err != nil || len(files) != 1 {
		report := pluginValidateReport{Warnings: []pluginToolIssue{}, Errors: []pluginToolIssue{{
			Stage: pluginToolStageUsage, Code: pluginToolStageUsage, Detail: "usage: lyrimuse-engine plugin-validate [--no-load] [--source-url <url>] <file>", tool: true,
		}}}
		writePluginToolReport(stdout, report)
		return pluginToolExitToolError
	}
	report, code := pluginValidate(defaultPluginToolEnv(), files[0], opts)
	writePluginToolReport(stdout, report)
	return code
}
