package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"net/http"
	"net/url"
	"regexp"
	"slices"
	"strings"
	"sync"
	"time"
	"unicode/utf8"
)

// 歌词源插件的凭据(清单里 type 是 secret 的设置项)。值由 App 存进登录钥匙串,引擎只读;脚本拿不到值,只能在 host/fetch 的
// 请求头里写占位符 `{{secret:<名字>}}`,由引擎在这一跳真正发出去的那一步换成值(pluginOutbound.Do 调 fill)。
//
// 换不换由 vet 定,每一跳发之前都问一次:
//   - 占位符只许出现在请求头的值里。地址、正文里有的,这个请求不发;
//   - 只换发往清单 hosts 里的主机、并且走 https 或者发往本机 / 内网主机的请求。明文发往公网主机的不发;
//   - 名字要是清单声明的 secret 项,而且用户填过、钥匙串里读得到。
//
// 跟随重定向跳到另一个源(协议、主机、端口有一样不同)时,带占位符的请求头不带过去(pluginFetcher.fetch)。应答里原样出现
// 的凭据值在交给脚本之前换回占位符(scrub)。值不进日志、不进状态文件、不进 plugin-test 的输出,也不出现在任何发往
// plugin-host 的报文里。见 09 章决策 496。

const (
	// pluginSecretMarker:占位符的开头。地址、正文里出现它就拒。
	pluginSecretMarker = "{{secret:"
	// pluginSecretMaxBytes:一个凭据的值最多多少字节。
	pluginSecretMaxBytes = 1024
	// pluginSecretScrubMinBytes:值至少这么长才从应答里换回占位符;更短的值在正常内容里也会碰巧出现。
	pluginSecretScrubMinBytes = 4
	// pluginSecretRetry:钥匙串读不出、或者读到的里面没有要的那一项时,隔多久再读。
	pluginSecretRetry = time.Minute
)

// pluginSecretPlaceholderRe:请求头的值里一个写对了的占位符。
var pluginSecretPlaceholderRe = regexp.MustCompile(`\{\{secret:([A-Za-z][A-Za-z0-9_-]{0,31})\}\}`)

// host/fetch 因为凭据占位符被拒时的 data.reason(-32803)。
const (
	pluginSecretPlacement = "secretPlacement" // 占位符出现在地址或正文里
	pluginSecretInsecure  = "secretInsecure"  // 这一跳是明文发往公网主机
	pluginSecretUnknown   = "secretUnknown"   // 名字不是清单声明的 secret 项,或者占位符写得不对
	pluginSecretNotSet    = "secretNotSet"    // 用户没填,或者钥匙串里读不到
)

// pluginSecretReader 读一个插件存在钥匙串里的全部凭据(名字 → 值);没有条目返回 nil, nil。
type pluginSecretReader func() (map[string]string, error)

// pluginSecretService:一个插件的凭据在钥匙串里的服务名。账号跟凭据保险箱同一条规则(credentialVaultAccount),内容是
// 一份 JSON(名字 → 值)的 base64。App 的 LyricPluginSecretStore 写的是同一个条目。
func pluginSecretService(pluginID string) string { return appBundleID() + ".lyric-plugin." + pluginID }

// pluginKeychainSecrets:从登录钥匙串读 pluginID 的凭据。App 报钥匙串锁着时不起 security。
func pluginKeychainSecrets(pluginID string) pluginSecretReader {
	return func() (map[string]string, error) {
		dir := configDir()
		if dir == "" {
			return nil, nil
		}
		if keychainLockedHint() {
			return nil, errKeychainLocked
		}
		data, err := readKeychainItem(pluginSecretService(pluginID), credentialVaultAccount(dir))
		if err != nil || data == nil {
			return nil, err
		}
		var values map[string]string
		if json.Unmarshal(data, &values) != nil {
			return nil, errors.New("keychain item is not a JSON object of strings")
		}
		return values, nil
	}
}

// pluginSecretReaderFor:一个装着的插件的凭据从哪读。测试换成假的(TestMain)。
var pluginSecretReaderFor = pluginKeychainSecrets

// pluginSecretValueOK:一个凭据的值能不能放进请求头:非空、不超过 pluginSecretMaxBytes、合法 UTF-8、没有控制字符。
func pluginSecretValueOK(value string) bool {
	return value != "" && len(value) <= pluginSecretMaxBytes && utf8.ValidString(value) && !pluginTextHasControl(value)
}

// pluginSecrets 是一个加载着的插件的凭据。nil = 这个插件没有凭据可用(请求头里写了占位符一律拒)。
type pluginSecrets struct {
	source   string
	settings *pluginSettings
	read     pluginSecretReader
	logf     func(format string, args ...any)

	mu sync.Mutex
	// values:最近一次从钥匙串读到的;loaded:读成过。
	values map[string]string
	loaded bool
	// retryAt:这之前不再读钥匙串。
	retryAt time.Time
}

// newPluginSecrets:清单没声明 secret 项时返回 nil。
func newPluginSecrets(source string, m *pluginManifest, settings *pluginSettings, read pluginSecretReader, logf func(string, ...any)) *pluginSecrets {
	if len(m.secretNames()) == 0 || read == nil {
		return nil
	}
	return &pluginSecrets{source: source, settings: settings, read: read, logf: logf}
}

// declared:name 是不是清单声明的 secret 项。
func (s *pluginSecrets) declared(name string) bool {
	if s == nil {
		return false
	}
	return slices.ContainsFunc(s.settings.decls, func(d pluginSettingDecl) bool { return d.Name == name && d.Type == pluginSettingSecret })
}

// value:名叫 name 的凭据的值。用户没填、钥匙串读不出、里面没有这一项、值不能用时 ok 为 false。钥匙串在第一次用到时
// 才读,读到之后记在内存里。
func (s *pluginSecrets) value(name string) (value string, ok bool) {
	if !s.declared(name) || !s.settings.secretFilled(name) {
		return "", false
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if now := time.Now(); (!s.loaded || s.values[name] == "") && !now.Before(s.retryAt) {
		s.retryAt = now.Add(pluginSecretRetry)
		values, err := s.read()
		switch {
		case err != nil:
			if s.logf != nil {
				s.logf("lyrics: %s credentials could not be read from the keychain, requests that need them are refused: %v", s.source, err)
			}
		default:
			s.values, s.loaded = values, true
		}
	}
	value = s.values[name]
	return value, pluginSecretValueOK(value)
}

// pluginSecretNames:请求头的值里写对了的占位符各自的名字(不重复);malformed 是值里还有没写对的占位符开头。
func pluginSecretNames(header http.Header) (names []string, malformed bool) {
	for _, values := range header {
		for _, value := range values {
			if !strings.Contains(value, pluginSecretMarker) {
				continue
			}
			for _, match := range pluginSecretPlaceholderRe.FindAllStringSubmatch(value, -1) {
				if !slices.Contains(names, match[1]) {
					names = append(names, match[1])
				}
			}
			malformed = malformed || strings.Contains(pluginSecretPlaceholderRe.ReplaceAllString(value, ""), pluginSecretMarker)
		}
	}
	slices.Sort(names)
	return names, malformed
}

// pluginHeaderCarriesSecret:这个请求头的值里有没有占位符的开头。
func pluginHeaderCarriesSecret(values []string) bool {
	return slices.ContainsFunc(values, func(v string) bool { return strings.Contains(v, pluginSecretMarker) })
}

func pluginSecretDenied(reason, message string) *pluginWireError {
	return newPluginWireError(rpcDenied, message, "reason", reason)
}

// vet 在一跳发出去之前核它的凭据占位符,返回 nil 才许发。rule 是这一跳命中的清单规则。names 是请求头里要换的那几个
// 凭据的名字,没有占位符时为空。
func (s *pluginSecrets) vet(target *url.URL, header http.Header, body []byte, rule pluginHostRule) (names []string, denied *pluginWireError) {
	address := target.String()
	if unescaped, err := url.PathUnescape(address); err == nil {
		address += "\n" + unescaped
	}
	if strings.Contains(address, pluginSecretMarker) || bytes.Contains(body, []byte(pluginSecretMarker)) {
		return nil, pluginSecretDenied(pluginSecretPlacement, "a secret placeholder can only be used in a request header value")
	}
	names, malformed := pluginSecretNames(header)
	if malformed {
		return nil, pluginSecretDenied(pluginSecretUnknown, "malformed secret placeholder")
	}
	if len(names) == 0 {
		return nil, nil
	}
	for _, name := range names {
		if !s.declared(name) {
			return nil, pluginSecretDenied(pluginSecretUnknown, "the manifest declares no secret setting named "+name)
		}
	}
	if rule.Scheme != "https" && !rule.Private {
		return nil, pluginSecretDenied(pluginSecretInsecure, "a secret is not sent to a public host over plain http")
	}
	for _, name := range names {
		if _, ok := s.value(name); !ok {
			return nil, pluginSecretDenied(pluginSecretNotSet, "the secret setting "+name+" has no value")
		}
	}
	return names, nil
}

// fill 把请求头的值里的占位符换成凭据的值,交回一份新的请求头。只在 vet 放行之后、这一跳真正发出去的那一步调。
func (s *pluginSecrets) fill(header http.Header) http.Header {
	out := make(http.Header, len(header))
	for name, values := range header {
		filled := make([]string, len(values))
		for i, value := range values {
			filled[i] = pluginSecretPlaceholderRe.ReplaceAllStringFunc(value, func(placeholder string) string {
				secret, _ := s.value(pluginSecretPlaceholderRe.FindStringSubmatch(placeholder)[1])
				return secret
			})
		}
		out[name] = filled
	}
	return out
}

// scrub 把应答里原样出现的凭据值换回占位符:应答头的值、应答体、最终地址。names 是这个请求发出去时换过的那几个凭据。
func (s *pluginSecrets) scrub(names []string, result *pluginFetchResult) {
	for _, name := range names {
		secret, ok := s.value(name)
		if !ok || len(secret) < pluginSecretScrubMinBytes {
			continue
		}
		placeholder := pluginSecretMarker + name + "}}"
		result.URL = strings.ReplaceAll(result.URL, secret, placeholder)
		result.Body = bytes.ReplaceAll(result.Body, []byte(secret), []byte(placeholder))
		for header, values := range result.Header {
			for i, value := range values {
				result.Header[header][i] = strings.ReplaceAll(value, secret, placeholder)
			}
		}
	}
}
