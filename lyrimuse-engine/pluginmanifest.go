package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"math"
	"net/netip"
	"net/url"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"unicode"
	"unicode/utf8"
)

// 歌词源插件的清单:插件文件开头那段 JSON 注释。这里从插件文件里取出清单、逐项校验、生成运行时登记用的描述符
// (pluginManifest.descriptor)。清单里登记校验(admitDynamicLyricSource)不许的东西在这一层就拒,带规则代码
// (pluginManifestRule*)和给人看的原因。校验过的这一份留在引擎这边:白名单、限额、轮次、平台曲目编号的键都按它判,
// 发给 plugin-host 的只是原文(Raw)。见 09 章决策 402。

const (
	// pluginFileMaxBytes:插件文件的大小上限。
	pluginFileMaxBytes = 512 << 10
	// pluginManifestMarker:清单注释的开头,必须是插件文件里的第一样东西(前面只许有 BOM 和空白)。
	pluginManifestMarker = "/* @lyrimuse-plugin"
	// pluginAPIVersion:这一版引擎认的清单 apiVersion。实验期只认逐字相同的。
	pluginAPIVersion = "0.1"
	// pluginSourcePrefix:插件的源名是它加清单的 id。
	pluginSourcePrefix = "plugin:"
	// pluginPublicSource:发出这台机器的来源字段里插件来源一律写这个,不带 id;跟 App 的 LyricPluginSource.anonymousName 同一个值。
	pluginPublicSource = "plugin"

	pluginDefaultMaxResponseBytes   = 2 << 20
	pluginMaxMaxResponseBytes       = 16 << 20
	pluginDefaultMaxRequestsPerCall = 8
	pluginMaxMaxRequestsPerCall     = 16
	pluginDefaultFetchTop           = 3
	pluginMaxFetchTop               = 5
	pluginDefaultRatePerSec         = 1.0
	pluginMinRatePerSec             = 0.05
	// pluginRateBurst:每个插件的令牌桶最多攒几次。
	pluginRateBurst = 5
	// pluginHourlyBudget:每个插件后台一小时的请求额度。
	pluginHourlyBudget = 60
	// pluginDayQuotaReserve:对方用应答头报每日额度(X-RateLimit-Remaining-Day)时,这一天剩到这么多次就只留给前台。
	// 跟内置来源用的是同一个数。
	pluginDayQuotaReserve = megalobizDayQuotaReserve

	pluginManifestMaxHosts = 32
	// pluginMaxLyricsRevision:清单 lyricsRevision 的上限。
	pluginMaxLyricsRevision   = 1000000
	pluginManifestMaxTextSize = 500
	// pluginManifestMaxSettings:清单 settings 最多声明几项。
	pluginManifestMaxSettings = 8
	// pluginSettingLabelMaxRunes / pluginSettingDescriptionMaxRunes / pluginSettingPlaceholderMaxRunes:一个设置项的
	// label、description、placeholder 各最多几个字符。
	pluginSettingLabelMaxRunes       = 60
	pluginSettingDescriptionMaxRunes = 200
	pluginSettingPlaceholderMaxRunes = 100
)

// 清单 settings 里一项的 type。
const (
	// pluginSettingText:用户填的一段文本,脚本读得到(ctx.settings.get)。
	pluginSettingText = "text"
	// pluginSettingSecret:凭据。值在钥匙串里,脚本读不到,只能在请求头里写占位符由引擎替换(pluginsecrets.go)。
	pluginSettingSecret = "secret"
)

// 清单没过校验的规则代码(pluginManifestError.Rule)。
const (
	pluginManifestRuleFileSize         = "file_size"          // 插件文件超过 512 KB
	pluginManifestRuleEncoding         = "encoding"           // 插件文件不是合法的 UTF-8
	pluginManifestRuleHeader           = "header"             // 文件开头不是清单注释,或者注释没有收尾
	pluginManifestRuleJSON             = "json"               // 清单不是一个 JSON 对象
	pluginManifestRuleID               = "id"                 // id 缺了,或者不是小写的反向域名
	pluginManifestRuleName             = "name"               // name 缺了、是空的、太长或带控制字符
	pluginManifestRuleVersion          = "version"            // version 缺了,或者不是 semver
	pluginManifestRuleAPIVersion       = "api_version"        // apiVersion 缺了,或者不是这一版引擎认的那一个
	pluginManifestRuleMinLyrimuse      = "min_lyrimuse"       // minLyrimuse 不是 semver,或者高于当前版本
	pluginManifestRuleTextField        = "text_field"         // author / homepage / description 类型不对、太长或带控制字符
	pluginManifestRuleHosts            = "hosts"              // hosts 缺了、是空的,或者某一项写法不合规
	pluginManifestRuleHostsWildcard    = "hosts_wildcard"     // 通配写法不是「*.」加至少两段的域名
	pluginManifestRuleHostsPrivatePort = "hosts_private_port" // 本机 / 内网主机没带端口
	pluginManifestRuleProvides         = "provides"           // provides 缺了、是空的,或者有不认识的取值
	pluginManifestRuleRounds           = "rounds"             // rounds 不是 all / onDemand
	pluginManifestRuleRequery          = "requery"            // requery 不是 host / self
	pluginManifestRuleISRCLookup       = "isrc_lookup"        // isrcLookup 不是布尔值
	pluginManifestRuleLyricsRevision   = "lyrics_revision"    // lyricsRevision 不是 1 到 1000000 的整数
	pluginManifestRuleExternalIDs      = "external_ids"       // externalIds 不是字符串数组
	pluginManifestRulePeerIDs          = "peer_ids"           // peerIds 不是字符串数组
	pluginManifestRuleLimits           = "limits"             // limits 的某一项类型不对或超出许声明的范围
	pluginManifestRuleProbe            = "probe"              // probe 缺 title / artist,或者类型不对
	pluginManifestRuleUpdateURL        = "update_url"         // updateURL 不是 http(s) 地址,或者主机不在 hosts 和安装来源里
	pluginManifestRulePublicKey        = "public_key"         // publicKey 不是 32 字节 Ed25519 公钥的标准 base64
	pluginManifestRuleSettings         = "settings"           // settings 不是合规的设置项数组(名字、type、label、条数)
	pluginManifestRuleFolder           = "folder"             // folder 不是对象,或者它的 description / required 类型不对
)

// 清单的警告代码(pluginManifestWarning.Rule):不拒,对应的内容当没写。
const (
	pluginManifestWarnUnknownField      = "unknown_field"       // 这一版不认识、或者还不支持的字段
	pluginManifestWarnUnknownExternalID = "unknown_external_id" // externalIds 里引擎不认识的键
	pluginManifestWarnUnknownPeerID     = "unknown_peer_id"     // peerIds 里引擎不认识的键
	pluginManifestWarnUnknownLimit      = "unknown_limit"       // limits 里不认识的键
)

// pluginManifestError:清单没过校验。
type pluginManifestError struct {
	// Rule:没过的那一条,pluginManifestRule* 之一。
	Rule string
	// Field:清单里的哪个字段(hosts 的某一项写成 `hosts[2]`);跟具体字段无关时为空。
	Field string
	// Detail:给人看的说明。
	Detail string
}

func (e *pluginManifestError) Error() string {
	if e.Field == "" {
		return fmt.Sprintf("plugin manifest rejected (%s): %s", e.Rule, e.Detail)
	}
	return fmt.Sprintf("plugin manifest rejected (%s) at %s: %s", e.Rule, e.Field, e.Detail)
}

// pluginManifestWarning:清单里被忽略的内容。
type pluginManifestWarning struct {
	Rule, Field, Detail string
}

// pluginProvides:清单 provides 许写的取值。
var pluginProvides = []string{"word", "line", "plain", "translation", "romanization", "instrumental", "background", "duet", "songwriters"}

// pluginExternalIDKeys:清单 externalIds 许声明的平台曲目编号的键。
var pluginExternalIDKeys = []string{
	"appleMusic", "spotify", "youtube", "netease", "qqMusic", "amazonMusic", "sodaMusic", "kugou", "kuwo", "kkbox",
}

// pluginManifestFields:这一版认的清单字段。
var pluginManifestFields = []string{
	"id", "name", "version", "apiVersion", "minLyrimuse", "author", "homepage", "description", "hosts", "provides",
	"rounds", "requery", "isrcLookup", "lyricsRevision", "externalIds", "peerIds", "limits", "probe", "updateURL", "publicKey",
	"settings", "folder",
}

var (
	pluginIDRe      = regexp.MustCompile(`^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]*[a-z0-9])?)+$`)
	pluginSemverRe  = regexp.MustCompile(`^(\d+)\.(\d+)\.(\d+)(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?$`)
	pluginHostLabel = regexp.MustCompile(`^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$`)
	// pluginSettingNameRe:设置项的名字。占位符 `{{secret:<名字>}}` 里写的就是它。
	pluginSettingNameRe = regexp.MustCompile(`^[A-Za-z][A-Za-z0-9_-]{0,31}$`)
)

// pluginLimits:清单能调的几项限额,没写的是默认值。
type pluginLimits struct {
	// MaxResponseBytes:单个应答体(解压后)的上限。
	MaxResponseBytes int
	// MaxRequestsPerCall:一次调用累计能发几个 host/fetch。
	MaxRequestsPerCall int
	// FetchTop:过闸之后取前几条去取词。
	FetchTop int
	// RatePerSec:这个插件的令牌桶每秒补几个。
	RatePerSec float64
}

// pluginProbeTrack:清单自带的探测曲。
type pluginProbeTrack struct {
	Title, Artist, Album string
	DurationSecs         float64
}

// pluginSettingDecl 是清单 settings 里的一项:要用户填的一个设置。
type pluginSettingDecl struct {
	// Name:名字,一份清单里不重复。
	Name string
	// Type:pluginSettingText 或 pluginSettingSecret。
	Type string
	// Label:界面上这一项的标题;Description:标题下面的说明;Placeholder:输入框里的占位文字。后两样可以为空。
	Label, Description, Placeholder string
	// Required:没填时这个来源不接任务(结论 NEEDS_SETUP)。
	Required bool
}

// pluginFolderDecl 是清单的 folder:它要用户选一个文件夹,读里面的歌词文件(pluginfolder.go)。
type pluginFolderDecl struct {
	// Description:界面上「文件夹」那一项下面的说明,可以为空。
	Description string
	// Required:没选时这个来源不接任务(结论 NEEDS_SETUP)。
	Required bool
}

// pluginManifest 是校验过的清单。
type pluginManifest struct {
	ID, Name, Version, APIVersion              string
	MinLyrimuse, Author, Homepage, Description string
	// Hosts:网络白名单。
	Hosts pluginHostRules
	// Provides:它声明会交的内容,pluginProvides 的子集。
	Provides []string
	// OnDemand:rounds 是 onDemand(只在用户此刻在听、在找的轮次里问)。
	OnDemand bool
	// SelfRequery:requery 是 self(引擎每轮只调一次 search,不换写法)。
	SelfRequery bool
	// ISRCLookup:isrcLookup 是 true(它会按 query.isrc 直接找这条录音,参加按 ISRC 补取那一轮)。
	ISRCLookup bool
	// LyricsRevision:lyricsRevision,它交的歌词内容的修订号;没写是 0(选中的条目不记、不重取)。
	LyricsRevision int
	// ExternalIDs:它声明要用的平台曲目编号的键,只留引擎认识的。
	ExternalIDs []string
	// PeerIDs:它声明要用的、别的来源这一轮找到的平台曲目编号的键,只留引擎认识的。
	PeerIDs []string
	Limits  pluginLimits
	// Probe:探测曲,没写是 nil。
	Probe     *pluginProbeTrack
	UpdateURL string
	// PublicKey:清单的 publicKey(Ed25519 公钥的标准 base64),没写是空串。更新要用同一把钥签名是 App 判的,引擎加载时不看它。
	PublicKey string
	// Settings:它声明要用户填的设置项,按清单里写的先后。
	Settings []pluginSettingDecl
	// Folder:它声明要用户选一个文件夹;没声明是 nil。
	Folder *pluginFolderDecl
	// Raw:清单 JSON 的原文,plugin/load 发给 plugin-host 的是这一份。
	Raw json.RawMessage
}

// pluginManifestOptions:校验时要跟引擎这边对的两样。
type pluginManifestOptions struct {
	// HostVersion:当前的 Lyrimuse 版本,跟 minLyrimuse 比;不是 semver(开发构建)时不比。
	HostVersion string
	// InstallHost:安装来源的主机(小写、不带端口),updateURL 的主机可以是它;本地文件安装时为空。
	InstallHost string
}

// sourceName:这个插件在缓存、留痕、统计里的源名。
func (m *pluginManifest) sourceName() string { return pluginSourcePrefix + m.ID }

// publicSourceName:要发出这台机器的来源名。插件来源换成 pluginPublicSource,别的原样。见 09 章决策 503。
func publicSourceName(source string) string {
	if strings.HasPrefix(source, pluginSourcePrefix) {
		return pluginPublicSource
	}
	return source
}

func (m *pluginManifest) provides(what string) bool { return slices.Contains(m.Provides, what) }

// setting:清单声明的名叫 name 的设置项。
func (m *pluginManifest) setting(name string) (pluginSettingDecl, bool) {
	for _, decl := range m.Settings {
		if decl.Name == name {
			return decl, true
		}
	}
	return pluginSettingDecl{}, false
}

// secretNames:清单声明的凭据类设置项的名字,按清单里写的先后。
func (m *pluginManifest) secretNames() []string {
	var names []string
	for _, decl := range m.Settings {
		if decl.Type == pluginSettingSecret {
			names = append(names, decl.Name)
		}
	}
	return names
}

// parsePluginFile 从插件文件全文里取出清单并校验。清单注释必须是文件里的第一样东西:`/* @lyrimuse-plugin`、一个 JSON
// 对象、`*/`。不执行文件里的任何代码。
func parsePluginFile(text []byte, opts pluginManifestOptions) (*pluginManifest, []pluginManifestWarning, error) {
	if len(text) > pluginFileMaxBytes {
		return nil, nil, &pluginManifestError{pluginManifestRuleFileSize, "", fmt.Sprintf("plugin file is %d bytes, the limit is %d", len(text), pluginFileMaxBytes)}
	}
	if !utf8.Valid(text) {
		return nil, nil, &pluginManifestError{pluginManifestRuleEncoding, "", "plugin file is not valid UTF-8"}
	}
	head := bytes.TrimLeftFunc(bytes.TrimPrefix(text, []byte("\ufeff")), unicode.IsSpace)
	if !bytes.HasPrefix(head, []byte(pluginManifestMarker)) {
		return nil, nil, &pluginManifestError{pluginManifestRuleHeader, "", "plugin file must start with the " + pluginManifestMarker + " comment"}
	}
	body := head[len(pluginManifestMarker):]
	end := bytes.Index(body, []byte("*/"))
	if end < 0 {
		return nil, nil, &pluginManifestError{pluginManifestRuleHeader, "", "manifest comment is not closed"}
	}
	return parsePluginManifest(body[:end], opts)
}

// parsePluginManifest 校验清单 JSON。返回的警告是被忽略的内容(不认识的字段、不认识的编号键),不影响安装。
func parsePluginManifest(raw []byte, opts pluginManifestOptions) (*pluginManifest, []pluginManifestWarning, error) {
	var fields map[string]json.RawMessage
	if err := json.Unmarshal(raw, &fields); err != nil || fields == nil {
		return nil, nil, &pluginManifestError{pluginManifestRuleJSON, "", "manifest must be a JSON object"}
	}
	v := &pluginManifestValidator{fields: fields, opts: opts}
	m := &pluginManifest{Raw: json.RawMessage(bytes.TrimSpace(raw))}
	steps := []func(*pluginManifest) *pluginManifestError{
		v.identity, v.versions, v.texts, v.hosts, v.provides, v.modes, v.externalIDs, v.peerIDs, v.limits, v.probe, v.updateURL, v.publicKey, v.settings, v.folder,
	}
	for _, step := range steps {
		if err := step(m); err != nil {
			return nil, nil, err
		}
	}
	for _, name := range pluginSortedKeys(fields) {
		if !slices.Contains(pluginManifestFields, name) {
			v.warn(pluginManifestWarnUnknownField, name, "not supported by this version, ignored")
		}
	}
	return m, v.warnings, nil
}

func pluginSortedKeys[V any](m map[string]V) []string {
	keys := make([]string, 0, len(m))
	for k := range m {
		keys = append(keys, k)
	}
	slices.Sort(keys)
	return keys
}

// pluginManifestValidator 逐组校验清单的字段。
type pluginManifestValidator struct {
	fields   map[string]json.RawMessage
	opts     pluginManifestOptions
	warnings []pluginManifestWarning
}

func (v *pluginManifestValidator) warn(rule, field, detail string) {
	v.warnings = append(v.warnings, pluginManifestWarning{rule, field, detail})
}

// has:清单里写了这个字段(写成 null 算没写)。
func (v *pluginManifestValidator) has(name string) bool {
	raw, ok := v.fields[name]
	return ok && string(bytes.TrimSpace(raw)) != "null"
}

// text:字符串字段。没写时 ok 为真、值为空;写了但不是字符串时 ok 为假。
func (v *pluginManifestValidator) text(name string) (s string, ok bool) {
	if !v.has(name) {
		return "", true
	}
	if json.Unmarshal(v.fields[name], &s) != nil {
		return "", false
	}
	return s, true
}

func pluginTextHasControl(s string) bool {
	return strings.ContainsFunc(s, unicode.IsControl)
}

func (v *pluginManifestValidator) identity(m *pluginManifest) *pluginManifestError {
	id, ok := v.text("id")
	if !ok || len(id) > 100 || !pluginIDRe.MatchString(id) {
		return &pluginManifestError{pluginManifestRuleID, "id", "id must be a lowercase reverse-domain name such as org.example.my-source"}
	}
	name, ok := v.text("name")
	name = strings.TrimSpace(name)
	if !ok || name == "" || utf8.RuneCountInString(name) > 80 || pluginTextHasControl(name) {
		return &pluginManifestError{pluginManifestRuleName, "name", "name must be 1 to 80 characters without control characters"}
	}
	m.ID, m.Name = id, name
	return nil
}

func (v *pluginManifestValidator) versions(m *pluginManifest) *pluginManifestError {
	version, ok := v.text("version")
	if !ok || !pluginSemverRe.MatchString(version) {
		return &pluginManifestError{pluginManifestRuleVersion, "version", "version must be semver such as 1.2.0"}
	}
	api, ok := v.text("apiVersion")
	if !ok || api != pluginAPIVersion {
		return &pluginManifestError{pluginManifestRuleAPIVersion, "apiVersion",
			fmt.Sprintf("apiVersion must be the string %q, the only plugin API this Lyrimuse runs; the script says %q", pluginAPIVersion, api)}
	}
	min, ok := v.text("minLyrimuse")
	if !ok || (min != "" && !pluginSemverRe.MatchString(min)) {
		return &pluginManifestError{pluginManifestRuleMinLyrimuse, "minLyrimuse", "minLyrimuse must be semver such as 1.15.0"}
	}
	if min != "" && pluginSemverRe.MatchString(v.opts.HostVersion) && pluginSemverLess(v.opts.HostVersion, min) {
		return &pluginManifestError{pluginManifestRuleMinLyrimuse, "minLyrimuse",
			fmt.Sprintf("needs Lyrimuse %s or later, this is %s", min, v.opts.HostVersion)}
	}
	m.Version, m.APIVersion, m.MinLyrimuse = version, api, min
	return nil
}

// pluginSemverLess:a 的「主.次.修订」是不是小于 b 的。两个都要是 pluginSemverRe 认的写法;预发布、构建标识不比。
func pluginSemverLess(a, b string) bool {
	pa, pb := pluginSemverRe.FindStringSubmatch(a), pluginSemverRe.FindStringSubmatch(b)
	for i := 1; i <= 3; i++ {
		x, _ := strconv.Atoi(pa[i])
		y, _ := strconv.Atoi(pb[i])
		if x != y {
			return x < y
		}
	}
	return false
}

func (v *pluginManifestValidator) texts(m *pluginManifest) *pluginManifestError {
	for name, into := range map[string]*string{"author": &m.Author, "homepage": &m.Homepage, "description": &m.Description} {
		s, ok := v.text(name)
		if !ok || len(s) > pluginManifestMaxTextSize || pluginTextHasControl(s) {
			return &pluginManifestError{pluginManifestRuleTextField, name,
				fmt.Sprintf("%s must be a string of at most %d bytes without control characters", name, pluginManifestMaxTextSize)}
		}
		*into = strings.TrimSpace(s)
	}
	if m.Homepage != "" {
		if u, err := url.Parse(m.Homepage); err != nil || (u.Scheme != "https" && u.Scheme != "http") || u.Host == "" {
			return &pluginManifestError{pluginManifestRuleTextField, "homepage", "homepage must be an http(s) URL"}
		}
	}
	return nil
}

func (v *pluginManifestValidator) hosts(m *pluginManifest) *pluginManifestError {
	var list []string
	if !v.has("hosts") || json.Unmarshal(v.fields["hosts"], &list) != nil || len(list) == 0 || len(list) > pluginManifestMaxHosts {
		return &pluginManifestError{pluginManifestRuleHosts, "hosts",
			fmt.Sprintf("hosts must be an array of 1 to %d host strings", pluginManifestMaxHosts)}
	}
	for i, s := range list {
		rule, err := parsePluginHostRule(s)
		if err != nil {
			err.Field = fmt.Sprintf("hosts[%d]", i)
			return err
		}
		if !slices.Contains(m.Hosts, rule) {
			m.Hosts = append(m.Hosts, rule)
		}
	}
	return nil
}

func (v *pluginManifestValidator) provides(m *pluginManifest) *pluginManifestError {
	var list []string
	if !v.has("provides") || json.Unmarshal(v.fields["provides"], &list) != nil || len(list) == 0 {
		return &pluginManifestError{pluginManifestRuleProvides, "provides", "provides must be a non-empty array"}
	}
	for _, p := range list {
		if !slices.Contains(pluginProvides, p) {
			return &pluginManifestError{pluginManifestRuleProvides, "provides",
				fmt.Sprintf("%q is not one of %s", p, strings.Join(pluginProvides, ", "))}
		}
		if !slices.Contains(m.Provides, p) {
			m.Provides = append(m.Provides, p)
		}
	}
	return nil
}

func (v *pluginManifestValidator) modes(m *pluginManifest) *pluginManifestError {
	rounds, ok := v.text("rounds")
	if !ok || (v.has("rounds") && rounds != "all" && rounds != "onDemand") {
		return &pluginManifestError{pluginManifestRuleRounds, "rounds", `rounds must be "all" or "onDemand"`}
	}
	requery, ok := v.text("requery")
	if !ok || (v.has("requery") && requery != "host" && requery != "self") {
		return &pluginManifestError{pluginManifestRuleRequery, "requery", `requery must be "host" or "self"`}
	}
	m.OnDemand, m.SelfRequery = rounds == "onDemand", requery == "self"
	if v.has("isrcLookup") && json.Unmarshal(v.fields["isrcLookup"], &m.ISRCLookup) != nil {
		return &pluginManifestError{pluginManifestRuleISRCLookup, "isrcLookup", "isrcLookup must be true or false"}
	}
	if v.has("lyricsRevision") {
		var n float64
		if json.Unmarshal(v.fields["lyricsRevision"], &n) != nil || n != math.Trunc(n) || n < 1 || n > pluginMaxLyricsRevision {
			return &pluginManifestError{pluginManifestRuleLyricsRevision, "lyricsRevision",
				fmt.Sprintf("lyricsRevision must be an integer from 1 to %d", pluginMaxLyricsRevision)}
		}
		m.LyricsRevision = int(n)
	}
	return nil
}

func (v *pluginManifestValidator) externalIDs(m *pluginManifest) *pluginManifestError {
	keys, err := v.idKeys("externalIds", pluginExternalIDKeys, pluginManifestRuleExternalIDs, pluginManifestWarnUnknownExternalID)
	m.ExternalIDs = keys
	return err
}

func (v *pluginManifestValidator) peerIDs(m *pluginManifest) *pluginManifestError {
	keys, err := v.idKeys("peerIds", pluginPeerIDKeys, pluginManifestRulePeerIDs, pluginManifestWarnUnknownPeerID)
	m.PeerIDs = keys
	return err
}

// idKeys:清单里一个「平台曲目编号的键」列表(field),只留 known 里有的、去重、保持写的先后;不是字符串数组按 rule
// 拒绝,不认识的键按 warning 出警告并忽略。没写这个字段交 nil。
func (v *pluginManifestValidator) idKeys(field string, known []string, rule, warning string) ([]string, *pluginManifestError) {
	if !v.has(field) {
		return nil, nil
	}
	var list []string
	if json.Unmarshal(v.fields[field], &list) != nil {
		return nil, &pluginManifestError{rule, field, field + " must be an array of strings"}
	}
	var keys []string
	for _, key := range list {
		switch {
		case !slices.Contains(known, key):
			v.warn(warning, field, fmt.Sprintf("%q is not a known id key, ignored", key))
		case !slices.Contains(keys, key):
			keys = append(keys, key)
		}
	}
	return keys, nil
}

func (v *pluginManifestValidator) limits(m *pluginManifest) *pluginManifestError {
	m.Limits = pluginLimits{
		MaxResponseBytes: pluginDefaultMaxResponseBytes, MaxRequestsPerCall: pluginDefaultMaxRequestsPerCall,
		FetchTop: pluginDefaultFetchTop, RatePerSec: pluginDefaultRatePerSec,
	}
	if !v.has("limits") {
		return nil
	}
	var given map[string]json.RawMessage
	if json.Unmarshal(v.fields["limits"], &given) != nil || given == nil {
		return &pluginManifestError{pluginManifestRuleLimits, "limits", "limits must be an object"}
	}
	whole := func(name string, lo, hi int, into *int) *pluginManifestError {
		raw, ok := given[name]
		if !ok {
			return nil
		}
		var n float64
		if json.Unmarshal(raw, &n) != nil || n != math.Trunc(n) || n < float64(lo) || n > float64(hi) {
			return &pluginManifestError{pluginManifestRuleLimits, "limits." + name, fmt.Sprintf("%s must be an integer from %d to %d", name, lo, hi)}
		}
		*into = int(n)
		return nil
	}
	if err := whole("maxResponseBytes", 1, pluginMaxMaxResponseBytes, &m.Limits.MaxResponseBytes); err != nil {
		return err
	}
	if err := whole("maxRequestsPerCall", 1, pluginMaxMaxRequestsPerCall, &m.Limits.MaxRequestsPerCall); err != nil {
		return err
	}
	if err := whole("fetchTop", 1, pluginMaxFetchTop, &m.Limits.FetchTop); err != nil {
		return err
	}
	if raw, ok := given["ratePerSec"]; ok {
		var rate float64
		if json.Unmarshal(raw, &rate) != nil || rate < pluginMinRatePerSec || rate > pluginDefaultRatePerSec {
			return &pluginManifestError{pluginManifestRuleLimits, "limits.ratePerSec",
				fmt.Sprintf("ratePerSec must be a number from %g to %g", pluginMinRatePerSec, pluginDefaultRatePerSec)}
		}
		m.Limits.RatePerSec = rate
	}
	for _, name := range pluginSortedKeys(given) {
		if !slices.Contains([]string{"maxResponseBytes", "maxRequestsPerCall", "fetchTop", "ratePerSec"}, name) {
			v.warn(pluginManifestWarnUnknownLimit, "limits."+name, "not a known limit, ignored")
		}
	}
	return nil
}

func (v *pluginManifestValidator) probe(m *pluginManifest) *pluginManifestError {
	if !v.has("probe") {
		return nil
	}
	var given struct {
		Title        *string  `json:"title"`
		Artist       *string  `json:"artist"`
		Album        *string  `json:"album"`
		DurationSecs *float64 `json:"durationSecs"`
	}
	bad := &pluginManifestError{pluginManifestRuleProbe, "probe", "probe needs a non-empty title and artist; album is a string, durationSecs a non-negative number"}
	if json.Unmarshal(v.fields["probe"], &given) != nil || given.Title == nil || given.Artist == nil {
		return bad
	}
	p := &pluginProbeTrack{Title: strings.TrimSpace(*given.Title), Artist: strings.TrimSpace(*given.Artist)}
	if given.Album != nil {
		p.Album = strings.TrimSpace(*given.Album)
	}
	if given.DurationSecs != nil {
		p.DurationSecs = *given.DurationSecs
	}
	if p.Title == "" || p.Artist == "" || p.DurationSecs < 0 || pluginTextHasControl(p.Title+p.Artist+p.Album) {
		return bad
	}
	m.Probe = p
	return nil
}

func (v *pluginManifestValidator) updateURL(m *pluginManifest) *pluginManifestError {
	raw, ok := v.text("updateURL")
	if !ok {
		return &pluginManifestError{pluginManifestRuleUpdateURL, "updateURL", "updateURL must be a string"}
	}
	if raw == "" {
		return nil
	}
	u, err := url.Parse(raw)
	if err != nil || u.User != nil {
		return &pluginManifestError{pluginManifestRuleUpdateURL, "updateURL", "updateURL must be a URL without credentials"}
	}
	fromInstallHost := u.Scheme == "https" && v.opts.InstallHost != "" && strings.EqualFold(u.Hostname(), v.opts.InstallHost)
	if _, listed := m.Hosts.match(u); !listed && !fromInstallHost {
		return &pluginManifestError{pluginManifestRuleUpdateURL, "updateURL", "updateURL must point at a host in hosts or at the host the plugin was installed from"}
	}
	m.UpdateURL = raw
	return nil
}

func (v *pluginManifestValidator) publicKey(m *pluginManifest) *pluginManifestError {
	raw, ok := v.text("publicKey")
	if _, valid := parsePluginPublicKey(raw); !ok || (raw != "" && !valid) {
		return &pluginManifestError{pluginManifestRulePublicKey, "publicKey", "publicKey must be an Ed25519 public key: 32 bytes in standard base64 (44 characters)"}
	}
	m.PublicKey = raw
	return nil
}

// folder 校验清单的 folder:一个对象,description 可省(最多 pluginSettingDescriptionMaxRunes 个字符、不带控制字符),
// required 是布尔值。对象里不认识的键忽略。
func (v *pluginManifestValidator) folder(m *pluginManifest) *pluginManifestError {
	if !v.has("folder") {
		return nil
	}
	bad := func(field, detail string) *pluginManifestError {
		return &pluginManifestError{pluginManifestRuleFolder, field, detail}
	}
	var given map[string]json.RawMessage
	if json.Unmarshal(v.fields["folder"], &given) != nil || given == nil {
		return bad("folder", "folder must be an object")
	}
	decl := &pluginFolderDecl{}
	if raw, has := given["description"]; has && string(bytes.TrimSpace(raw)) != "null" {
		if json.Unmarshal(raw, &decl.Description) != nil {
			return bad("folder.description", "description must be a string")
		}
		decl.Description = strings.TrimSpace(decl.Description)
		if utf8.RuneCountInString(decl.Description) > pluginSettingDescriptionMaxRunes || pluginTextHasControl(decl.Description) {
			return bad("folder.description", fmt.Sprintf("description must be at most %d characters without control characters", pluginSettingDescriptionMaxRunes))
		}
	}
	if raw, has := given["required"]; has && string(bytes.TrimSpace(raw)) != "null" && json.Unmarshal(raw, &decl.Required) != nil {
		return bad("folder.required", "required must be true or false")
	}
	m.Folder = decl
	return nil
}

// settings 校验清单的 settings:最多 pluginManifestMaxSettings 项的数组,每项是对象,name 合 pluginSettingNameRe 且不
// 重复,type 是 text 或 secret,label 必填;description、placeholder 可省,required 是布尔值。项里不认识的键忽略。
func (v *pluginManifestValidator) settings(m *pluginManifest) *pluginManifestError {
	if !v.has("settings") {
		return nil
	}
	var list []map[string]json.RawMessage
	if json.Unmarshal(v.fields["settings"], &list) != nil || len(list) > pluginManifestMaxSettings {
		return &pluginManifestError{pluginManifestRuleSettings, "settings",
			fmt.Sprintf("settings must be an array of at most %d objects", pluginManifestMaxSettings)}
	}
	for i, item := range list {
		field := fmt.Sprintf("settings[%d]", i)
		bad := func(detail string) *pluginManifestError {
			return &pluginManifestError{pluginManifestRuleSettings, field, detail}
		}
		if item == nil {
			return bad("each setting must be an object")
		}
		text := func(key string, maxRunes int, required bool) (string, bool) {
			raw, has := item[key]
			if !has || string(bytes.TrimSpace(raw)) == "null" {
				return "", !required
			}
			var s string
			if json.Unmarshal(raw, &s) != nil {
				return "", false
			}
			s = strings.TrimSpace(s)
			return s, (s != "" || !required) && utf8.RuneCountInString(s) <= maxRunes && !pluginTextHasControl(s)
		}
		decl := pluginSettingDecl{}
		var ok bool
		if decl.Name, ok = text("name", 32, true); !ok || !pluginSettingNameRe.MatchString(decl.Name) {
			return bad("name must start with a letter and use at most 32 letters, digits, - or _")
		}
		if _, dup := m.setting(decl.Name); dup {
			return bad(fmt.Sprintf("the name %q is declared twice", decl.Name))
		}
		if decl.Type, ok = text("type", 16, true); !ok || (decl.Type != pluginSettingText && decl.Type != pluginSettingSecret) {
			return bad(`type must be "text" or "secret"`)
		}
		if decl.Label, ok = text("label", pluginSettingLabelMaxRunes, true); !ok {
			return bad(fmt.Sprintf("label must be 1 to %d characters without control characters", pluginSettingLabelMaxRunes))
		}
		if decl.Description, ok = text("description", pluginSettingDescriptionMaxRunes, false); !ok {
			return bad(fmt.Sprintf("description must be a string of at most %d characters", pluginSettingDescriptionMaxRunes))
		}
		if decl.Placeholder, ok = text("placeholder", pluginSettingPlaceholderMaxRunes, false); !ok {
			return bad(fmt.Sprintf("placeholder must be a string of at most %d characters", pluginSettingPlaceholderMaxRunes))
		}
		if raw, has := item["required"]; has && string(bytes.TrimSpace(raw)) != "null" && json.Unmarshal(raw, &decl.Required) != nil {
			return bad("required must be true or false")
		}
		m.Settings = append(m.Settings, decl)
	}
	return nil
}

// pluginHostRule 是清单 hosts 里的一项:许这个插件请求的一组「协议、主机、端口」。
type pluginHostRule struct {
	// Scheme:"https" 或 "http"。不写协议的是 https;明文要显式写 `http://`。
	Scheme string
	// Host:小写的主机名或 IP 字面量(IPv6 不带方括号)。通配规则存的是 `*.` 后面的那一段。
	Host string
	// Wildcard:认 Host 恰好多一层的子域,不认 Host 自己、不认更深的子域。
	Wildcard bool
	Port     int
	// Private:本机 / 内网主机(localhost、*.local、内网 IP 字面量)。这类主机必须带端口,连接时只许落到本机 / 内网地址;
	// 别的主机连接时不许落到这些地址。
	Private bool
}

// parsePluginHostRule 解析清单 hosts 的一项。
func parsePluginHostRule(s string) (pluginHostRule, *pluginManifestError) {
	bad := func(rule, detail string) (pluginHostRule, *pluginManifestError) {
		return pluginHostRule{}, &pluginManifestError{Rule: rule, Detail: fmt.Sprintf("%q: %s", s, detail)}
	}
	rest, scheme := strings.ToLower(strings.TrimSpace(s)), "https"
	if i := strings.Index(rest, "://"); i >= 0 {
		scheme, rest = rest[:i], rest[i+3:]
	}
	if scheme != "https" && scheme != "http" {
		return bad(pluginManifestRuleHosts, "only http and https are allowed")
	}
	host, port, hasPort := rest, 0, false
	switch {
	case strings.HasPrefix(rest, "["):
		end := strings.Index(rest, "]")
		if end < 0 || (end+1 < len(rest) && rest[end+1] != ':') {
			return bad(pluginManifestRuleHosts, "malformed IPv6 literal")
		}
		host = rest[1:end]
		if end+1 < len(rest) {
			hasPort = true
			rest = rest[end+1:]
		}
	case strings.Count(rest, ":") == 1:
		hasPort = true
		host, rest = rest[:strings.Index(rest, ":")], rest[strings.Index(rest, ":"):]
	case strings.Count(rest, ":") > 1:
		return bad(pluginManifestRuleHosts, "an IPv6 literal must be in brackets")
	}
	if hasPort {
		n, err := strconv.Atoi(rest[1:])
		if err != nil || n < 1 || n > 65535 {
			return bad(pluginManifestRuleHosts, "port must be 1 to 65535")
		}
		port = n
	} else if scheme == "http" {
		port = 80
	} else {
		port = 443
	}
	rule := pluginHostRule{Scheme: scheme, Host: host, Port: port}
	if strings.Contains(host, "*") {
		rule.Host, rule.Wildcard = strings.TrimPrefix(host, "*."), true
		if strings.Contains(rule.Host, "*") || (!strings.Contains(rule.Host, ".") && rule.Host != "local") {
			return bad(pluginManifestRuleHostsWildcard, "a wildcard is `*.` followed by a domain of at least two labels, and matches one extra label")
		}
	}
	if addr, err := netip.ParseAddr(rule.Host); err == nil {
		rule.Host, rule.Private = addr.Unmap().String(), pluginAddrIsLocal(addr)
	} else {
		if len(rule.Host) > 253 {
			return bad(pluginManifestRuleHosts, "host name is too long")
		}
		for _, label := range strings.Split(rule.Host, ".") {
			if !pluginHostLabel.MatchString(label) {
				return bad(pluginManifestRuleHosts, "write a host name with an optional port, without a path or credentials")
			}
		}
		rule.Private = pluginHostNameIsLocal(rule.Host)
	}
	if rule.Private && !hasPort {
		return bad(pluginManifestRuleHostsPrivatePort, "a local or private-network host must name its port")
	}
	return rule, nil
}

// pluginHostNameIsLocal:主机名按字面是不是本机 / 内网的(localhost、.localhost、.local)。host 是小写的。
func pluginHostNameIsLocal(host string) bool {
	return host == "localhost" || host == "local" || strings.HasSuffix(host, ".localhost") || strings.HasSuffix(host, ".local")
}

func pluginPrefixes(list ...string) []netip.Prefix {
	out := make([]netip.Prefix, 0, len(list))
	for _, s := range list {
		out = append(out, netip.MustParsePrefix(s))
	}
	return out
}

// pluginLocalPrefixes:算作本机 / 内网的地址段:回环、未指定地址所在的 0.0.0.0/8、私网、运营商级 NAT(100.64.0.0/10)、
// 链路本地、唯一本地、组播、受限广播。198.18.0.0/15 不在里面:代理的 fake-ip 模式把所有域名解析到这一段,算进去会拒掉
// 全部插件请求。`::` 和 `::1` 由 pluginEmbeddedV4Prefixes 的 ::/96 折成 0.0.0.0、0.0.0.1 之后落在 0.0.0.0/8 里。
var pluginLocalPrefixes = pluginPrefixes(
	"127.0.0.0/8", "0.0.0.0/8", "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "100.64.0.0/10",
	"169.254.0.0/16", "224.0.0.0/4", "255.255.255.255/32",
	"fe80::/10", "fc00::/7", "ff00::/8",
)

// pluginEmbeddedV4Prefixes:低 32 位是一个 IPv4 地址的 IPv6 段:IPv4 兼容写法 `::a.b.c.d`、NAT64 的 `64:ff9b::/96`。
// 落在里面的地址按那个 IPv4 判。
var pluginEmbeddedV4Prefixes = pluginPrefixes("::/96", "64:ff9b::/96")

// pluginAddrIsLocal:addr 是不是本机 / 内网地址。带区域(`%en0`)的按去掉区域的地址判;IPv4 映射的、内嵌 IPv4 的 IPv6
// 地址按里面的 IPv4 判。
func pluginAddrIsLocal(addr netip.Addr) bool {
	addr = addr.WithZone("").Unmap()
	if addr.Is6() && slices.ContainsFunc(pluginEmbeddedV4Prefixes, func(p netip.Prefix) bool { return p.Contains(addr) }) {
		raw := addr.As16()
		addr = netip.AddrFrom4([4]byte(raw[12:]))
	}
	for _, p := range pluginLocalPrefixes {
		if p.Contains(addr) {
			return true
		}
	}
	return false
}

// matches:u 的协议、主机、端口是不是这条规则许的。
func (r pluginHostRule) matches(u *url.URL) bool {
	if !strings.EqualFold(u.Scheme, r.Scheme) {
		return false
	}
	port := 443
	if r.Scheme == "http" {
		port = 80
	}
	if p := u.Port(); p != "" {
		n, err := strconv.Atoi(p)
		if err != nil {
			return false
		}
		port = n
	}
	if port != r.Port {
		return false
	}
	host := strings.TrimSuffix(strings.ToLower(u.Hostname()), ".")
	if addr, err := netip.ParseAddr(host); err == nil {
		host = addr.Unmap().String()
	}
	if !r.Wildcard {
		return host == r.Host
	}
	label, ok := strings.CutSuffix(host, "."+r.Host)
	return ok && label != "" && !strings.Contains(label, ".")
}

// allowsAddr:按这条规则发的请求,建立连接时能不能落到 addr。声明成本机 / 内网的只许落到本机 / 内网地址,别的反过来。
func (r pluginHostRule) allowsAddr(addr netip.Addr) bool {
	return pluginAddrIsLocal(addr) == r.Private
}

// pluginHostRules 是一份清单的网络白名单。
type pluginHostRules []pluginHostRule

// match:u 命中的那条规则。
func (rs pluginHostRules) match(u *url.URL) (pluginHostRule, bool) {
	for _, r := range rs {
		if r.matches(u) {
			return r, true
		}
	}
	return pluginHostRule{}, false
}

// descriptor 生成这个插件运行时登记用的描述符。取值都落在登记校验(admitDynamicLyricSource)许的范围里:联网源、
// 不带特权位和任何函数字段、不带主机规则;名次填非 0 只表示参加,实际名次由登记表排到内置之后;清单声明了 isrcLookup
// 的参加按 ISRC 补取那一轮(isrcLookupDirect),它报的 ISRC 照旧不记。
func (m *pluginManifest) descriptor() *ProviderDescriptor {
	d := &ProviderDescriptor{
		Name: m.sourceName(), Kind: providerKindNetwork, Rounds: roundsAll,
		HourlyBudget: pluginHourlyBudget, DayQuotaReserve: pluginDayQuotaReserve,
		// 烘在正文里的译文只摘不接:插件要交译文就放进 translation。
		Baked: bakedStripOnly,
		// 自己交背景人声轨的插件,正文里的括号是它判成主唱的部分,不再拆。
		ParenBackground:  !m.provides("background"),
		InstrumentalRank: 1, SongwritersRank: 1,
		Assembly: &CandidateAssembly{
			Reads: fieldWordTiming | fieldRomanization | fieldSourceDuration | fieldAlbum | fieldLanguage | fieldPlainText |
				fieldISRC | fieldBackground | fieldCover | fieldSourceURL | fieldCanonicalArtist,
			Translation: translationDeclared, Instrumental: instrumentalDeclared,
		},
	}
	if m.OnDemand {
		d.Rounds = roundsOnDemand
	}
	if m.ISRCLookup {
		d.ISRCLookup = isrcLookupDirect
	}
	if m.Probe != nil {
		d.Probe = &ProbeTrack{Artist: m.Probe.Artist, Title: m.Probe.Title}
	}
	return d
}
