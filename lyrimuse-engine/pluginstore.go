package main

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"strings"
)

// 装在本机的歌词源插件怎么从目录里读出来、哪些许加载。插件目录是数据目录下的 plugins/,一个插件一个子目录,目录名就是
// 插件 id,里面两个文件:plugin.js(插件文件全文)和 meta.json(App 安装时写的:文件的 sha256、用户确认过的主机名单和
// 限额等);清单声明了设置项的另有 settings.json(用户填的值,pluginsettings.go),没有它 = 一项都没填。引擎是最后一道关,不信写这两个文件的一方:每一项都自己再核一遍,有一项对不上就不加载,原因是
// pluginNotLoaded* 里的一个代码。见 09 章决策 408。

const (
	// pluginsDirName:数据目录下放插件的子目录。
	pluginsDirName = "plugins"
	// pluginScriptFileName / pluginMetaFileName:一个插件目录里的两个文件。
	pluginScriptFileName = "plugin.js"
	pluginMetaFileName   = "meta.json"
	// pluginMetaMaxBytes:meta.json 的大小上限。
	pluginMetaMaxBytes = 64 << 10
	// pluginMaxLoaded:同时加载的插件数上限。
	pluginMaxLoaded = 10
)

// 一个装着的插件没被加载的原因(installedPlugin.Reason)。写进给 App 读的状态文件,是稳定的代码。
const (
	pluginNotLoadedDisabled         = "disabled"           // 它自己的开关没开
	pluginNotLoadedDirName          = "dir_name"           // 目录名不是合规的插件 id
	pluginNotLoadedUnreadable       = "unreadable"         // plugin.js 不在、不是普通文件或读不出来
	pluginNotLoadedMetaMissing      = "meta_missing"       // meta.json 不在、不是普通文件或读不出来
	pluginNotLoadedMetaInvalid      = "meta_invalid"       // meta.json 不是要的形状
	pluginNotLoadedSHA256           = "sha256_mismatch"    // plugin.js 的内容跟安装时记下的不一样
	pluginNotLoadedAPIVersion       = "api_version"        // 清单的 apiVersion 不是这一版引擎认的那一个
	pluginNotLoadedManifest         = "manifest_invalid"   // 清单没过校验(Detail 是清单的规则代码)
	pluginNotLoadedIDMismatch       = "id_mismatch"        // 清单的 id 跟目录名不一样
	pluginNotLoadedWiderHosts       = "wider_hosts"        // 清单的主机名单里有用户没确认过的
	pluginNotLoadedWiderLimits      = "wider_limits"       // 清单的限额比用户确认过的高
	pluginNotLoadedWiderRounds      = "wider_rounds"       // 用户确认的是只在前台问,清单要的是所有轮次
	pluginNotLoadedWiderExternalIDs = "wider_external_ids" // 清单要的平台曲目编号里有用户没确认过的
	pluginNotLoadedWiderPeerIDs     = "wider_peer_ids"     // 清单要的别的来源找到的曲目编号里有用户没确认过的
	pluginNotLoadedWiderSecrets     = "wider_secrets"      // 清单声明的凭据类设置项里有用户没确认过的
	pluginNotLoadedWiderFolder      = "wider_folder"       // 清单要读一个文件夹,用户确认时它还不要
	pluginNotLoadedAutoDisabled     = "auto_disabled"      // 连着出错被自动停用(Detail 是 pluginAutoDisabled*),等用户再打开
	pluginNotLoadedOverLimit        = "over_limit"         // 排在它前面的已经有 pluginMaxLoaded 个
	pluginNotLoadedRejected         = "rejected"           // 登记表没收(Detail 是登记校验的规则代码)
)

// pluginMeta 是 meta.json 里引擎读的那几项。
type pluginMeta struct {
	// SHA256:安装时 plugin.js 全文的 sha256(十六进制)。
	SHA256 string
	// SourceHost:安装来源地址的主机(小写、不带端口);本地文件安装、或者来源不是 https 地址时为空。
	SourceHost string
	// Hosts:用户确认过的主机名单。
	Hosts pluginHostRules
	// Limits:用户确认过的限额,meta.json 里没写的项是默认值。
	Limits pluginLimits
	// OnDemand:用户确认的是只在前台问(rounds 是 onDemand)。
	OnDemand bool
	// ExternalIDs:用户确认过的平台曲目编号的键。
	ExternalIDs []string
	// PeerIDs:用户确认过的、别的来源找到的平台曲目编号的键。
	PeerIDs []string
	// Secrets:用户确认过的凭据类设置项的名字(meta.json 的 settings 里 type 是 secret 的那几项)。
	Secrets []string
	// Folder:用户确认时清单声明了要一个文件夹(meta.json 的 folder 是一个对象,照清单的 folder 写)。
	Folder bool
}

// parsePluginMeta 解 meta.json。sha256 和 hosts 必须有;limits、rounds、externalIds、peerIds、settings、folder 没写的按清单的
// 默认值算(用户确认的就是默认值)。主机名单、限额的写法跟清单里的一样,同一套解析。settings 是确认时清单声明的设置项
// (每项一个对象),引擎只读各项的 name 和 type。
func parsePluginMeta(raw []byte) (*pluginMeta, error) {
	var given struct {
		SourceURL   string            `json:"sourceURL"`
		SHA256      string            `json:"sha256"`
		Hosts       []string          `json:"hosts"`
		Limits      json.RawMessage   `json:"limits"`
		Rounds      *string           `json:"rounds"`
		ExternalIDs []json.RawMessage `json:"externalIds"`
		PeerIDs     []json.RawMessage `json:"peerIds"`
		Settings    []json.RawMessage `json:"settings"`
		Folder      json.RawMessage   `json:"folder"`
	}
	if err := json.Unmarshal(raw, &given); err != nil {
		return nil, errors.New("meta.json is not a JSON object of the expected shape")
	}
	meta := &pluginMeta{SHA256: strings.ToLower(given.SHA256)}
	if digest, err := hex.DecodeString(meta.SHA256); err != nil || len(digest) != sha256.Size {
		return nil, errors.New("sha256 must be 64 hexadecimal digits")
	}
	if len(given.Hosts) == 0 {
		return nil, errors.New("hosts must be a non-empty array")
	}
	for _, text := range given.Hosts {
		rule, err := parsePluginHostRule(text)
		if err != nil {
			return nil, fmt.Errorf("hosts: %s", err.Detail)
		}
		meta.Hosts = append(meta.Hosts, rule)
	}
	// 限额借清单那一套校验:取值范围、类型都一样。
	limits := &pluginManifest{}
	validator := &pluginManifestValidator{fields: map[string]json.RawMessage{}}
	if len(given.Limits) > 0 {
		validator.fields["limits"] = given.Limits
	}
	if err := validator.limits(limits); err != nil {
		return nil, fmt.Errorf("limits: %s", err.Detail)
	}
	meta.Limits = limits.Limits
	if given.Rounds != nil {
		switch *given.Rounds {
		case "all":
		case "onDemand":
			meta.OnDemand = true
		default:
			return nil, errors.New(`rounds must be "all" or "onDemand"`)
		}
	}
	for field, list := range map[string]struct {
		given []json.RawMessage
		into  *[]string
	}{"externalIds": {given.ExternalIDs, &meta.ExternalIDs}, "peerIds": {given.PeerIDs, &meta.PeerIDs}} {
		for _, item := range list.given {
			var key string
			if json.Unmarshal(item, &key) != nil {
				return nil, errors.New(field + " must be an array of strings")
			}
			*list.into = append(*list.into, key)
		}
	}
	for _, item := range given.Settings {
		var decl struct {
			Name *string `json:"name"`
			Type *string `json:"type"`
		}
		if json.Unmarshal(item, &decl) != nil || decl.Name == nil || decl.Type == nil {
			return nil, errors.New("settings must be an array of objects with a name and a type")
		}
		if *decl.Type == pluginSettingSecret {
			meta.Secrets = append(meta.Secrets, *decl.Name)
		}
	}
	if folder := bytes.TrimSpace(given.Folder); len(folder) > 0 && string(folder) != "null" {
		var decl map[string]json.RawMessage
		if json.Unmarshal(folder, &decl) != nil || decl == nil {
			return nil, errors.New("folder must be an object")
		}
		meta.Folder = true
	}
	if source, err := url.Parse(given.SourceURL); err == nil && source.Scheme == "https" {
		meta.SourceHost = strings.ToLower(source.Hostname())
	}
	return meta, nil
}

// pluginWiderThanConfirmed:清单要的比用户确认过的(meta)多在哪一项,返回对应的原因代码;都没超过返回空串。
// 主机按规则逐条比:清单里的每一条都要跟确认过的某一条完全相同,不做「通配盖住具体主机」这类推断。
func pluginWiderThanConfirmed(m *pluginManifest, meta *pluginMeta) string {
	for _, rule := range m.Hosts {
		if !slices.Contains(meta.Hosts, rule) {
			return pluginNotLoadedWiderHosts
		}
	}
	if m.Limits.MaxResponseBytes > meta.Limits.MaxResponseBytes || m.Limits.MaxRequestsPerCall > meta.Limits.MaxRequestsPerCall ||
		m.Limits.FetchTop > meta.Limits.FetchTop || m.Limits.RatePerSec > meta.Limits.RatePerSec {
		return pluginNotLoadedWiderLimits
	}
	if meta.OnDemand && !m.OnDemand {
		return pluginNotLoadedWiderRounds
	}
	for _, key := range m.ExternalIDs {
		if !slices.Contains(meta.ExternalIDs, key) {
			return pluginNotLoadedWiderExternalIDs
		}
	}
	for _, key := range m.PeerIDs {
		if !slices.Contains(meta.PeerIDs, key) {
			return pluginNotLoadedWiderPeerIDs
		}
	}
	for _, name := range m.secretNames() {
		if !slices.Contains(meta.Secrets, name) {
			return pluginNotLoadedWiderSecrets
		}
	}
	if m.Folder != nil && !meta.Folder {
		return pluginNotLoadedWiderFolder
	}
	return ""
}

// installedPlugin 是插件目录里的一个子目录过完关的结果。Reason 为空 = 许加载,这时 Manifest / Text / Digest 有值。
type installedPlugin struct {
	// Dir:子目录的名字。
	Dir string
	// Reason / Detail:没许加载的原因代码(pluginNotLoaded*)和补充(清单的规则代码、给人看的说明)。
	Reason, Detail string
	Manifest       *pluginManifest
	// Text:plugin.js 全文。
	Text string
	// Digest:plugin.js、meta.json(有 settings.json 时连它)几份内容合起来的指纹,变了就是这个插件换了。
	Digest string
	// Settings:settings.json 里用户填的;没有这个文件、读不出来、形状不对时为 nil(一项都没填)。
	Settings *pluginUserSettings
	// stamp:这几个文件的大小和修改时刻。没变就不重读。
	stamp string
}

func (p *installedPlugin) loadable() bool { return p.Reason == "" }

// errPluginFileTooLarge:插件目录里的一个文件超过了大小上限。
var errPluginFileTooLarge = errors.New("file is larger than the limit")

// readPluginFile 读插件目录里的一个文件:必须是普通文件(不跟符号链接),不超过 limit 字节。
func readPluginFile(path string, limit int) ([]byte, error) {
	info, err := os.Lstat(path)
	if err != nil {
		return nil, err
	}
	if !info.Mode().IsRegular() {
		return nil, errors.New("not a regular file")
	}
	f, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	data, err := io.ReadAll(io.LimitReader(f, int64(limit)+1))
	if err != nil {
		return nil, err
	}
	if len(data) > limit {
		return nil, errPluginFileTooLarge
	}
	return data, nil
}

// pluginFilesStamp:一个插件目录里引擎读的几个文件此刻的大小和修改时刻;读不到的那一个记成 "-"。
func pluginFilesStamp(dir string) string {
	var parts []string
	for _, name := range []string{pluginScriptFileName, pluginMetaFileName, pluginSettingsFileName} {
		info, err := os.Lstat(filepath.Join(dir, name))
		if err != nil {
			parts = append(parts, "-")
			continue
		}
		parts = append(parts, fmt.Sprintf("%d %d %s", info.Size(), info.ModTime().UnixNano(), info.Mode().Type()))
	}
	return strings.Join(parts, "|")
}

// inspectInstalledPlugin 给 root 下名叫 dir 的子目录过关(不看开关和数量上限):
//  1. 目录名是合规的插件 id;
//  2. plugin.js、meta.json 读得出来,meta.json 是要的形状;
//  3. plugin.js 的 sha256 跟 meta.json 记的一样;
//  4. 清单过校验(apiVersion 只认这一版引擎的那一个),清单的 id 就是目录名;
//  5. 清单的主机名单、限额、轮次、两类平台曲目编号、凭据类设置项、要不要文件夹不比 meta.json 里用户确认过的宽。
//
// settings.json 不在把关之列:它只是用户填的值,读不出来、形状不对按一项都没填算。
func inspectInstalledPlugin(root, dir string) *installedPlugin {
	p := &installedPlugin{Dir: dir, stamp: pluginFilesStamp(filepath.Join(root, dir))}
	refuse := func(reason, detail string) *installedPlugin {
		p.Reason, p.Detail = reason, detail
		return p
	}
	if len(dir) > 100 || !pluginIDRe.MatchString(dir) {
		return refuse(pluginNotLoadedDirName, "directory name is not a plugin id")
	}
	text, err := readPluginFile(filepath.Join(root, dir, pluginScriptFileName), pluginFileMaxBytes)
	if errors.Is(err, errPluginFileTooLarge) {
		return refuse(pluginNotLoadedManifest, pluginManifestRuleFileSize)
	}
	if err != nil {
		return refuse(pluginNotLoadedUnreadable, err.Error())
	}
	rawMeta, err := readPluginFile(filepath.Join(root, dir, pluginMetaFileName), pluginMetaMaxBytes)
	if errors.Is(err, errPluginFileTooLarge) {
		return refuse(pluginNotLoadedMetaInvalid, err.Error())
	}
	if err != nil {
		return refuse(pluginNotLoadedMetaMissing, err.Error())
	}
	meta, err := parsePluginMeta(rawMeta)
	if err != nil {
		return refuse(pluginNotLoadedMetaInvalid, err.Error())
	}
	digest := sha256.Sum256(text)
	if hex.EncodeToString(digest[:]) != meta.SHA256 {
		return refuse(pluginNotLoadedSHA256, "plugin.js is not the file that was installed")
	}
	manifest, _, err := parsePluginFile(text, pluginManifestOptions{HostVersion: clientVersion, InstallHost: meta.SourceHost})
	if err != nil {
		var invalid *pluginManifestError
		if errors.As(err, &invalid) && invalid.Rule == pluginManifestRuleAPIVersion {
			return refuse(pluginNotLoadedAPIVersion, invalid.Detail)
		}
		if invalid != nil {
			return refuse(pluginNotLoadedManifest, invalid.Rule)
		}
		return refuse(pluginNotLoadedManifest, err.Error())
	}
	if manifest.ID != dir {
		return refuse(pluginNotLoadedIDMismatch, "manifest id is "+manifest.ID)
	}
	if wider := pluginWiderThanConfirmed(manifest, meta); wider != "" {
		return refuse(wider, "the script asks for more than was confirmed when it was installed")
	}
	metaDigest := sha256.Sum256(rawMeta)
	p.Manifest, p.Text, p.Digest = manifest, string(text), meta.SHA256+":"+hex.EncodeToString(metaDigest[:])
	p.Settings, p.Digest = readPluginUserSettings(filepath.Join(root, dir, pluginSettingsFileName), p.Digest)
	return p
}

// readPluginUserSettings 读一个插件目录里的 settings.json。文件在(读得出来)时把它的内容并进指纹 digest:用户改了设置,
// 这个插件按内容换新处理。文件不在时指纹不变。读不出来、形状不对的交 nil。
func readPluginUserSettings(path, digest string) (*pluginUserSettings, string) {
	raw, err := readPluginFile(path, pluginSettingsMaxBytes)
	if err != nil {
		if !errors.Is(err, os.ErrNotExist) {
			noteFileErr("read", path, err)
		}
		return nil, digest
	}
	sum := sha256.Sum256(raw)
	digest += ":" + hex.EncodeToString(sum[:])
	settings, err := parsePluginUserSettings(raw)
	if err != nil {
		noteFileErr("parse", path, err)
		return nil, digest
	}
	return settings, digest
}

// scanInstalledPlugins 把插件目录过一遍:每个子目录一项,按目录名排。开关没开的不读它的文件;开着、过了关的按目录名
// 排,第 pluginMaxLoaded 个之后的不加载。known 是上一遍的结果:这几个文件的大小和修改时刻都没变的沿用,不重读。
// 目录读不出来(还没装过插件)时返回空。这几个文件指 pluginFilesStamp 看的那几个。
//
// health 是自动停用的账本(nil = 不管这件事):过了关却停用着的标 auto_disabled、不占名额;开关没开的、目录已经不在的
// 丢掉它的出错记录,用户再打开时从头数。
func scanInstalledPlugins(root string, on map[string]bool, known map[string]*installedPlugin, health *pluginHealthLedger) []*installedPlugin {
	entries, err := os.ReadDir(root)
	if err != nil {
		return nil
	}
	var found []*installedPlugin
	var dirs []string
	loadable := 0
	for _, entry := range entries {
		if !entry.IsDir() {
			continue
		}
		dir := entry.Name()
		dirs = append(dirs, dir)
		if !on[dir] {
			health.forget(dir)
			found = append(found, &installedPlugin{Dir: dir, Reason: pluginNotLoadedDisabled})
			continue
		}
		p := known[dir]
		// 上一遍开关没开的那一项没读过文件,stamp 是空的,这里一定对不上。
		if p == nil || p.stamp != pluginFilesStamp(filepath.Join(root, dir)) {
			p = inspectInstalledPlugin(root, dir)
		} else if p.Reason == pluginNotLoadedOverLimit || p.Reason == pluginNotLoadedAutoDisabled {
			// 排在它前面的有几个、它还停不停用着,都是每一遍现看的。
			copied := *p
			copied.Reason, copied.Detail = "", ""
			p = &copied
		}
		if p.loadable() {
			if reason, held := health.heldBack(dir, p.Digest); held {
				copied := *p
				copied.Reason, copied.Detail = pluginNotLoadedAutoDisabled, reason
				p = &copied
			}
		}
		if p.loadable() {
			if loadable++; loadable > pluginMaxLoaded {
				copied := *p
				copied.Reason, copied.Detail = pluginNotLoadedOverLimit, fmt.Sprintf("at most %d plugins are loaded", pluginMaxLoaded)
				p = &copied
			}
		}
		found = append(found, p)
	}
	health.retain(dirs)
	return found
}
