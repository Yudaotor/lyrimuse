package main

import (
	"encoding/json"
	"errors"
	"strings"
	"unicode/utf8"
)

// 歌词源插件的设置项:清单声明要用户填什么(pluginManifest.Settings),用户填的值由 App 写进插件目录里的 settings.json,
// 引擎只读。text 项的值就在这个文件里,脚本经 host/settings.get 读得到;secret 项的值在钥匙串里(pluginsecrets.go),
// 文件里只记它填没填。清单声明要一个文件夹的,用户选的路径也记在这个文件里(pluginfolder.go)。见 09 章决策 496。

const (
	// pluginSettingsFileName:插件目录里记用户填了什么的那个文件。App 写,引擎读;没有这个文件 = 一项都没填。
	pluginSettingsFileName = "settings.json"
	// pluginSettingsMaxBytes:settings.json 的大小上限。
	pluginSettingsMaxBytes = 64 << 10
	// pluginSettingTextMaxBytes:一个 text 项的值最多多少字节。
	pluginSettingTextMaxBytes = 1024
	// pluginSettingsFolderMaxBytes:settings.json 里 folder 那个路径最多多少字节。
	pluginSettingsFolderMaxBytes = 4096
	// pluginSettingsFileVersion:这一版认的 settings.json 的 version。
	pluginSettingsFileVersion = 1
)

// pluginUserSettings 是 settings.json 里引擎读的那几项。
type pluginUserSettings struct {
	// Values:text 项的值,键是设置项的名字。
	Values map[string]string
	// Secrets:填过的 secret 项,键是设置项的名字,值是 App 每次保存时换一个的记号(不是凭据本身,也不由凭据算出)。
	Secrets map[string]string
	// Folder:用户给这个插件选的文件夹的绝对路径;没选是空串。
	Folder string
}

// parsePluginUserSettings 解 settings.json:`{"version": 1, "values": {<名字>: <文本>}, "secrets": {<名字>: <记号>},
// "folder": <绝对路径>}`。不认识的键不看;值不是字符串的那一项丢掉。
func parsePluginUserSettings(raw []byte) (*pluginUserSettings, error) {
	var given struct {
		Version *float64                   `json:"version"`
		Values  map[string]json.RawMessage `json:"values"`
		Secrets map[string]json.RawMessage `json:"secrets"`
		Folder  json.RawMessage            `json:"folder"`
	}
	if err := json.Unmarshal(raw, &given); err != nil {
		return nil, errors.New("settings.json is not a JSON object of the expected shape")
	}
	if given.Version == nil || *given.Version != pluginSettingsFileVersion {
		return nil, errors.New("settings.json has a version this engine does not read")
	}
	texts := func(from map[string]json.RawMessage) map[string]string {
		out := map[string]string{}
		for name, raw := range from {
			var s string
			if json.Unmarshal(raw, &s) == nil {
				out[name] = s
			}
		}
		return out
	}
	settings := &pluginUserSettings{Values: texts(given.Values), Secrets: texts(given.Secrets)}
	if folder, ok := pluginJSONString(given.Folder); ok && len(folder) <= pluginSettingsFolderMaxBytes {
		settings.Folder = folder
	}
	return settings, nil
}

// pluginSettingTextOK:一个 text 项的值能不能用:非空、不超过 pluginSettingTextMaxBytes、合法 UTF-8、没有控制字符。
func pluginSettingTextOK(value string) bool {
	return value != "" && len(value) <= pluginSettingTextMaxBytes && utf8.ValidString(value) && !pluginTextHasControl(value)
}

// pluginSettings 是一个加载着的插件此刻的设置:清单声明的各项,加上用户填的。只读,插件目录里的文件变了总管会另建一份。
type pluginSettings struct {
	decls []pluginSettingDecl
	user  *pluginUserSettings
}

// newPluginSettings:user 为 nil = 一项都没填。
func newPluginSettings(m *pluginManifest, user *pluginUserSettings) *pluginSettings {
	if user == nil {
		user = &pluginUserSettings{}
	}
	return &pluginSettings{decls: m.Settings, user: user}
}

// text:名叫 name 的 text 项填的值。没声明、声明的不是 text、没填或者值不能用时 ok 为 false。
func (s *pluginSettings) text(name string) (value string, ok bool) {
	if s == nil {
		return "", false
	}
	for _, decl := range s.decls {
		if decl.Name == name && decl.Type == pluginSettingText {
			value = strings.TrimSpace(s.user.Values[name])
			return value, pluginSettingTextOK(value)
		}
	}
	return "", false
}

// secretFilled:名叫 name 的 secret 项用户填没填(只看 settings.json 的记录,不读钥匙串)。
func (s *pluginSettings) secretFilled(name string) bool {
	if s == nil {
		return false
	}
	for _, decl := range s.decls {
		if decl.Name == name && decl.Type == pluginSettingSecret {
			return s.user.Secrets[name] != ""
		}
	}
	return false
}

// filled:名叫 name 的设置项填没填,text 和 secret 都算。
func (s *pluginSettings) filled(name string) bool {
	_, ok := s.text(name)
	return ok || s.secretFilled(name)
}

// missing:清单标了 required、用户还没填的设置项的名字,按清单里写的先后。
func (s *pluginSettings) missing() []string {
	if s == nil {
		return nil
	}
	var names []string
	for _, decl := range s.decls {
		if decl.Required && !s.filled(decl.Name) {
			names = append(names, decl.Name)
		}
	}
	return names
}

// declares:清单声明了设置项。没声明的插件引擎握手时不报 host.settings,它的 plugin-host 调不到 host/settings.get。
func (s *pluginSettings) declares() bool { return s != nil && len(s.decls) > 0 }
