package main

import (
	"encoding/json"
	"errors"
	"fmt"
	_ "image/jpeg" // 注册 JPEG 解码器
	_ "image/png"  // 网易云取色缩略图有时是 PNG(content-type 却谎报 jpg)
	"os"
	"strings"
)

type config struct {
	Token   string `json:"listenbrainz_token"`
	User    string `json:"listenbrainz_user,omitempty"`
	APIRoot string `json:"api_root,omitempty"`
	// 自建状态中继(Cloudflare Worker+KV,取代 LB 作网页主数据源)。留空则不推。
	// StateRelayURL 形如 https://np.yudaotor.me;/push 写当前状态。历史现在完全走
	// state-worker 的 /history 端点读 LB 合并,采集器不再往这里写 /scrobble(旧端点
	// 早已下线,见 state-worker/src/index.js 顶部注释)。
	StateRelayURL   string `json:"state_relay_url,omitempty"`
	StateRelayToken string `json:"state_relay_token,omitempty"`
	// Last.fm 桥接：Mac 本地没在放时，把 iPhone(经 FastScrobbler→Last.fm)的
	// "正在播放"转发进 LB，让网页也显示手机上的播放。LastfmUser 留空则不启用桥接;
	// 只读用的 API Key 现在跟下面的 LastfmScrobbleAPIKey 是同一套凭据(见
	// lastfmBridgeAPIKey())——LastfmAPIKey 是合并前的独立只读 Key 字段,只为了让
	// 之前就配好桥接的老用户不用重新操作而继续读取,新配置不会再写入它。
	LastfmUser   string `json:"lastfm_user,omitempty"`
	LastfmAPIKey string `json:"lastfm_api_key,omitempty"`
	// Last.fm 镜像写入(独立于上面的桥接读取):把 Mac 播放也写进 Last.fm,让 Last.fm
	// 上留一份完整历史(不含 iPhone——那些数据本来就来自 Last.fm,镜像回去会自环)。
	// 三者都非空才启用镜像写入。凭证经一次性网页 OAuth 式授权换取,session key 永久
	// 有效。这套 API Key+Secret 同时也是桥接读取用的凭据(见 lastfmBridgeAPIKey())——
	// Last.fm 的只读方法不需要签名,同一对 key+secret 不必分成两套。
	LastfmScrobbleAPIKey     string `json:"lastfm_scrobble_api_key,omitempty"`
	LastfmScrobbleSecret     string `json:"lastfm_scrobble_secret,omitempty"`
	LastfmScrobbleSessionKey string `json:"lastfm_scrobble_session_key,omitempty"`
	// LastfmScrobbleUsername:打卡授权属于哪个账号(App 连接时写)。引擎只拿它认账号,见 lfmretry.go。
	LastfmScrobbleUsername string `json:"lastfm_scrobble_username,omitempty"`
	// LastfmScrobbleKeySource:session key 是用哪把 key 换来的,"builtin" = 内置 key(一键登录),其余 = 上面用户自己的 key。
	// session 只能配换它的那把 key 签名,写入照这个挑 key(lastfmWriterCreds);自己的 key 字段留着给只读请求用。
	LastfmScrobbleKeySource string `json:"lastfm_scrobble_key_source,omitempty"`
	// 用户自己填的翻译服务密钥(translate_userkey.go),用哪几家、什么顺序看 features.json 的 lyrics_translation_engines。
	// TranslateMicrosoftRegion:Azure 资源的区域(全局资源留空),不是凭据。
	TranslateMicrosoftKey    string `json:"translate_microsoft_key,omitempty"`
	TranslateMicrosoftRegion string `json:"translate_microsoft_region,omitempty"`
	TranslateDeepLKey        string `json:"translate_deepl_key,omitempty"`
	TranslateNiutransKey     string `json:"translate_niutrans_key,omitempty"`
	TranslateGoogleKey       string `json:"translate_google_key,omitempty"`
	// 大模型翻译(translate_llm.go):密钥是凭据;地址(各家的 base URL)和模型名不是。本机地址可以不填密钥。
	// TranslateLLMKeyScope 是 llmKeyScopeHost 时密钥按主机各存一把(TranslateLLMKeys:主机 → 密钥),
	// 读完配置由 resolveLLMKey 把地址所在主机那一把放进 TranslateLLMKey;单独一把的 translate_llm_key 不再读。
	TranslateLLMKey      string            `json:"translate_llm_key,omitempty"`
	TranslateLLMKeys     map[string]string `json:"translate_llm_keys,omitempty"`
	TranslateLLMKeyScope string            `json:"translate_llm_key_scope,omitempty"`
	TranslateLLMEndpoint string            `json:"translate_llm_endpoint,omitempty"`
	TranslateLLMModel    string            `json:"translate_llm_model,omitempty"`
	// 推送提醒的渠道列表和按事件选渠道,见 notifychannel.go。
	NotificationChannels []notifyChannel     `json:"notification_channels,omitempty"`
	NotificationRoutes   map[string][]string `json:"notification_routes,omitempty"`
	// 下面这组是渠道列表之前的单渠道写法,还没有 notification_channels 时当成一个渠道读(configNotifyChannels)。
	// NotificationPlatform 选平台("bark"默认/"dingtalk"/"wecom"/"discord"/
	// "feishu"/"serverchan"/"telegram"/"slack"),NotificationWebhookURL 是对应平台的 webhook 地址,留空
	// 则不推。
	//
	// 字段名 NotificationWebhookURL 与 JSON tag bark_url 不一致是有意保留:这个字段
	// 最早只支持 Bark,加了平台选择后为避免旧配置迁移成本,没有把 on-disk key 一并
	// 改名——Go 字段名换成通用名字就已经足够反映"不只是 Bark 专属"。
	NotificationPlatform   string `json:"notification_platform,omitempty"`
	NotificationWebhookURL string `json:"bark_url,omitempty"`
	// DingtalkSignSecret/FeishuSignSecret 只有对应平台的机器人开了"加签"安全设置时
	// 才需要填;留空则按未加签处理(钉钉要求机器人安全设置改成"自定义关键词"或不做
	// 校验;飞书不加签也能收到消息,只是少一层来源校验)。两个平台的签名算法本身不同
	// (细节见 notify.go 的 dingtalkSignedURL/feishuSign 注释),分开两个字段存,切换
	// 平台时不会互相污染。
	DingtalkSignSecret string `json:"dingtalk_sign_secret,omitempty"`
	FeishuSignSecret   string `json:"feishu_sign_secret,omitempty"`
	// TelegramChatID：Telegram 平台必填，推送发到哪个会话(个人是一串数字，群组以 -100 开头)。
	// 地址那一栏(NotificationWebhookURL)可以只填机器人 Token，见 notify.go telegramSendURL。
	TelegramChatID string `json:"telegram_chat_id,omitempty"`

	// 日志等级:debug / info / warn / error,默认 info;环境变量 LYRIMUSE_LOG_LEVEL
	// 优先。见 logsink.go。App 侧 ConfigStore 整份 JSON 原样读写,不认识的键不会被它抹掉。
	LogLevel string `json:"log_level,omitempty"`

	// 这次加载中被跳过的字段,给调用方打日志用。小写不导出,json 包不会碰它——
	// Go 侧从来只读 config.json、不写回(写入方是 Swift 那边的 ConfigStore)。
	loadIssues []string
}

// lastfmBridgeAPIKey 解析桥接/听歌报告/Top10 歌手统计这几个只读 Last.fm 调用该用
// 哪把 Key:优先用合并后的 Scrobble API Key(账号授权那一步填的同一套凭据,只读接口
// 不需要签名,直接复用);LastfmScrobbleAPIKey 为空时兜底老字段 LastfmAPIKey,兼容
// 合并之前就配好桥接、从没碰过账号授权那一步的老用户,不需要他们重新操作。
//
// 那是用户自己的 key;只读请求实际用哪把再经 lastfmReadKey 挑:没填、或自己的在被拒后歇着,用内置的(lastfmkeystate.go)。
func (c *config) lastfmBridgeAPIKey() string {
	return lastfmReadKey(c.lastfmOwnAPIKey())
}

// lastfmOwnAPIKey:用户自己填的 key(合并后的 Scrobble API Key,空就退老字段)。
func (c *config) lastfmOwnAPIKey() string {
	if c.LastfmScrobbleAPIKey != "" {
		return c.LastfmScrobbleAPIKey
	}
	return c.LastfmAPIKey
}

// lastfmReadPrimaryKey:只读请求的首选 key,不看歇没歇:自己的,没填就内置的。长期持有 key 的(编目匹配器)存它,每次请求再 lastfmReadKey。
func (c *config) lastfmReadPrimaryKey() string {
	if own := c.lastfmOwnAPIKey(); own != "" {
		return own
	}
	b, _ := lastfmBuiltin()
	return b.key
}

// lastfmWriterCreds:写入签名用的 key 和 secret,跟 session 换来时那把一致。session 是内置 key 换的而这次构建没有内置 key,返回空,写入不启用。
func (c *config) lastfmWriterCreds() (key, secret string) {
	if c.LastfmScrobbleKeySource == lastfmKeyRoleBuiltin {
		b, _ := lastfmBuiltin()
		return b.key, b.secret
	}
	return c.LastfmScrobbleAPIKey, c.LastfmScrobbleSecret
}

// loadConfig 读配置。**除了文件真的读不出来,它不会因为内容有问题而失败**。
//
// 不能改回严格的 json.Unmarshal:任何一个字段类型写错(手改配置、旧版本写下的
// 老格式、导入了别的机器的配置)都会让整份配置解析失败,而引擎挂的是
// KeepAlive 的 LaunchAgent,解析失败按 main.go 别处的 log.Fatalf 处理就会变成
// 起来就死的崩溃循环。代价完全不成比例:
// 采集播放状态、解析歌词、写本地缓存这些**核心功能一个字段都不需要**(main.go 里那句
// "no listenbrainz_token configured ... still work" 说的就是这件事),坏掉的往往只是
// 一个通知 webhook。一个字段的格式问题不该让悬浮歌词整个不显示。
//
// 所以改成逐字段解:能认的认下来,认不下来的记进 loadIssues 交给调用方打日志。
//
// 凭据不在文件里,在钥匙串的保险箱里,读完文件叠上去(credentialvault.go)。
func loadConfig(path string) (*config, error) {
	data, err := os.ReadFile(path)
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		// 只有这一种情况仍然是硬失败:文件在那儿但读不了(权限/IO),这跟"内容有问题"
		// 不同——它意味着我们对配置一无所知,而且重试很可能还是这个结果。
		return nil, fmt.Errorf("read config %s: %w", path, err)
	}
	return configFromBytes(overlayCredentials(data, currentCredentialVault())), nil
}

// trimCredentials 去掉凭据与地址字段的首尾空白。用户粘贴 token 常带尾随空格 / 换行:App 侧校验时去掉了
// 空白所以显示「已连接」,这边原样拼进请求头(`Token <token>`)就是一个带换行的非法 header 或认不出的
// token,提交全部失败还没有任何提示。App 存盘时也去一次,这里兜住手工改过、或旧版本存下的配置。
func (c *config) trimCredentials() {
	for _, f := range []*string{
		&c.Token, &c.User, &c.APIRoot, &c.StateRelayURL, &c.StateRelayToken,
		&c.LastfmUser, &c.LastfmAPIKey, &c.LastfmScrobbleAPIKey, &c.LastfmScrobbleSecret, &c.LastfmScrobbleSessionKey,
		&c.NotificationWebhookURL, &c.DingtalkSignSecret, &c.FeishuSignSecret, &c.TelegramChatID,
		&c.TranslateMicrosoftKey, &c.TranslateMicrosoftRegion, &c.TranslateDeepLKey, &c.TranslateNiutransKey, &c.TranslateGoogleKey,
		&c.TranslateLLMKey, &c.TranslateLLMEndpoint, &c.TranslateLLMModel,
	} {
		*f = strings.TrimSpace(*f)
	}
	for i := range c.NotificationChannels {
		c.NotificationChannels[i] = c.NotificationChannels[i].trimmed()
	}
}

// llmKeyScopeHost:translate_llm_key_scope 的这个值表示 App 已按主机分存大模型密钥(App 侧 TranslationLLMKeyring)。
const llmKeyScopeHost = "host"

// resolveLLMKey 按主机分存时,TranslateLLMKey 换成地址所在主机存的那一把;那个主机没存过、地址不合规都是空,
// 绝不退回单独一把的旧键或别的主机的。没打标记的旧配置照旧用单独一把。见 10 章决策 112。
func (c *config) resolveLLMKey() {
	if c.TranslateLLMKeyScope != llmKeyScopeHost {
		return
	}
	c.TranslateLLMKey = ""
	if host := llmKeyHost(c.TranslateLLMEndpoint); host != "" {
		c.TranslateLLMKey = strings.TrimSpace(c.TranslateLLMKeys[host])
	}
}

// configFromBytes 是 loadConfig 读完文件之后的那一半:逐字段解、补默认值、登记脱敏。
// data 为 nil 表示文件不存在。热重读(configreload.go)读到新内容后走同一条路,两边口径一致。
func configFromBytes(data []byte) *config {
	cfg := &config{}
	if data != nil {
		cfg.loadIssues = decodeConfigPerField(data, cfg)
	}
	if v := os.Getenv("LISTENBRAINZ_TOKEN"); v != "" {
		cfg.Token = v
	}
	cfg.trimCredentials()
	cfg.resolveLLMKey()
	if cfg.APIRoot == "" {
		cfg.APIRoot = "https://api.listenbrainz.org"
	}
	if cfg.NotificationPlatform == "" {
		// 旧配置文件没有这个字段(是这次新加的),默认按最早唯一支持过的 Bark 处理,
		// 不需要用户重新选一遍。
		cfg.NotificationPlatform = "bark"
	}
	// 把这份配置里的凭据登记进日志脱敏表。放在 loadConfig 里而不是各个调用方那边:
	// 每个子命令都会自己 loadConfig,登记在这里就一个都漏不掉(见 logscrub.go)。
	rememberConfigSecrets(cfg)
	return cfg
}

// decodeConfigPerField 把每个顶层 key 单独解一遍,一个字段的格式问题只影响它自己。
// 返回被跳过的字段说明(不含字段值——配置里有 token/secret/session key,这些串一个字
// 都不该出现在日志里)。
//
// 单独解的做法是"把这个 key 重新包成只含它的一份 JSON,再 Unmarshal 进 cfg 的副本",
// 而不是用反射按 tag 找字段:让 encoding/json 自己去做 key→字段 的映射,大小写规则、
// 内嵌类型、omitempty 这些全都跟一次性解出来时**完全一致**,不会因为手写映射而产生
// 第二套语义。副本成功了才写回 cfg,失败的那次不会留下半解析的痕迹。
func decodeConfigPerField(data []byte, cfg *config) []string {
	var raw map[string]json.RawMessage
	if err := json.Unmarshal(data, &raw); err != nil {
		// 整份文件的 JSON 语法就是坏的(少个括号、逗号),没有任何字段边界可言,一个也
		// 救不回来。仍然不失败:带着默认值继续跑,采集/歌词/缓存照常。
		return []string{fmt.Sprintf("整个配置文件解析失败(%v),本次按默认值运行", err)}
	}
	var issues []string
	for key, rawVal := range raw {
		single, err := json.Marshal(map[string]json.RawMessage{key: rawVal})
		if err != nil {
			issues = append(issues, fmt.Sprintf("%q: %v", key, err))
			continue
		}
		probe := *cfg
		if err := json.Unmarshal(single, &probe); err != nil {
			issues = append(issues, fmt.Sprintf("%q 格式不对,已跳过(%v)", key, err))
			continue
		}
		*cfg = probe
	}
	return issues
}
