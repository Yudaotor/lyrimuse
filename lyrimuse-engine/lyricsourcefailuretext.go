package main

// lyricSourceFailureTexts:失败原因的稳定代码 → 健康检查里写的中文。健康检查是给人看的中文报告,不经 App 的本地化;文字跟 App 侧
// LyricSourceFailureReason.swift 的简体原文逐字相同,两处一起改(TestLyricSourceFailureTextsMatchSwiftSide 守着)。只进设置页「测试」、
// 不会当成原因报到这里的(no_response、network_down)和自定义来源的(plugin_*)不收。
var lyricSourceFailureTexts = map[string]string{
	"lyricfind_region_restricted":   "YouTube Music 在当前网络所在地区不可用（地区限制，并非网络故障）",
	"lyricfind_rejected":            "YouTube Music 拒绝了请求（可能被限流或所在地区被拦截），并非这首歌曲无歌词，稍后重试通常可恢复",
	"lyricfind_endpoint_changed":    "YouTube Music 的歌词接口返回了无法识别的内容（接口可能已变更），并非这首歌曲无歌词，通常将在后续版本中修复",
	"netease_rate_limited":          "网易云音乐接口限流（短时间内请求过多，code 405），并非网络故障",
	"deezer_auth_failed":            "无法从 Deezer 获取匿名访问令牌（与歌曲是否有歌词无关，通常稍后重试即可恢复）",
	"deezer_rejected":               "Deezer 拒绝了请求（可能被限流或所在地区被拦截），并非这首歌曲无歌词，稍后重试通常可恢复",
	"deezer_endpoint_changed":       "Deezer 的搜索接口返回了无法识别的内容（接口可能已变更），并非这首歌曲无歌词，通常将在后续版本中修复",
	"applemusic_not_connected":      "尚未连接 Apple Music。可在「歌词来源」卡片底部点按「连接」登录（需要 Apple Music 订阅）",
	"applemusic_token_rejected":     "Apple Music 的登录已过期或被吊销（有效期 6 个月，Apple 不提供自动续期），请在「歌词来源」卡片底部重新连接",
	"applemusic_no_developer_token": "无法获取 Apple Music 接口的公共访问令牌（无法连接 music.apple.com），可能是网络问题，稍后重试通常可恢复",
	"applemusic_rejected":           "Apple Music 拒绝了请求（可能被限流或所在地区被拦截），并非这首歌曲无歌词，稍后重试通常可恢复",
	"applemusic_endpoint_changed":   "Apple Music 的搜索接口返回了无法识别的内容（接口可能已变更），并非这首歌曲无歌词，通常将在后续版本中修复",
	"soda_endpoint_changed":         "汽水音乐的歌词接口返回了无法识别的内容（接口可能已变更），并非这首歌曲无歌词，通常将在后续版本中修复",
	"zing_signature_rejected":       "Zing MP3 拒绝了内置的接口签名（网页版可能已升级），并非这首歌曲无歌词，通常将在后续版本中修复",
	"zing_rejected":                 "Zing MP3 拒绝了请求（可能被限流或所在地区被拦截），并非这首歌曲无歌词，稍后重试通常可恢复",
	"zing_endpoint_changed":         "Zing MP3 的接口返回了无法识别的内容（接口可能已变更），并非这首歌曲无歌词，通常将在后续版本中修复",
	"qq_rejected":                   "QQ 音乐的接口拒绝了请求（可能被限流或风控），并非这首歌曲无歌词，稍后重试通常可恢复",
	"kugou_rejected":                "酷狗音乐拒绝了请求（可能被限流或风控），并非这首歌曲无歌词，稍后重试通常可恢复",
	"kuwo_rejected":                 "酷我音乐拒绝了请求（可能被限流或风控），并非这首歌曲无歌词，稍后重试通常可恢复",
	"migu_rejected":                 "咪咕音乐拒绝了请求（可能被限流或风控），并非这首歌曲无歌词，稍后重试通常可恢复",
	"lrclib_rejected":               "LRCLIB 拒绝了请求（可能是所在网络或地区被拦截），并非这首歌曲无歌词",
	"amll_rejected":                 "AMLL 拒绝了请求（可能是所在网络或地区被拦截），并非这首歌曲无歌词",
	"petitlyrics_rejected":          "PetitLyrics 拒绝了请求（可能被限流或所在地区被拦截），并非这首歌曲无歌词，稍后重试通常可恢复",
	"petitlyrics_endpoint_changed":  "PetitLyrics 不再接受内置的访问编号或返回了无法识别的内容（接口可能已变更），并非这首歌曲无歌词，通常将在后续版本中修复",
	"vibe_rejected":                 "VIBE 拒绝了请求（可能被限流或所在地区被拦截），并非这首歌曲无歌词，稍后重试通常可恢复",
	"vibe_endpoint_changed":         "VIBE 的接口返回了无法识别的内容（接口可能已变更），并非这首歌曲无歌词，通常将在后续版本中修复",
	"genie_rejected":                "Genie 拒绝了请求（可能被限流或所在地区被拦截），并非这首歌曲无歌词，稍后重试通常可恢复",
	"genie_endpoint_changed":        "Genie 的接口返回了无法识别的内容（接口可能已变更），并非这首歌曲无歌词，通常将在后续版本中修复",
	"megalobiz_rejected":            "Megalobiz 拒绝了请求（可能被限流或所在地区被拦截），并非这首歌曲无歌词，稍后重试通常可恢复",
	"megalobiz_endpoint_changed":    "Megalobiz 的接口返回了无法识别的内容（接口可能已变更），并非这首歌曲无歌词，通常将在后续版本中修复",
	"betterlyrics_rejected":         "Better Lyrics 拒绝了请求（可能被限流或所在地区被拦截），并非这首歌曲无歌词，稍后重试通常可恢复",
	"betterlyrics_endpoint_changed": "Better Lyrics 的接口返回了无法识别的内容（接口可能已变更），并非这首歌曲无歌词，通常将在后续版本中修复",
	"unison_rejected":               "Unison 拒绝了请求（可能被限流或所在地区被拦截），并非这首歌曲无歌词，稍后重试通常可恢复",
	"unison_endpoint_changed":       "Unison 的接口返回了无法识别的内容（接口可能已变更），并非这首歌曲无歌词，通常将在后续版本中修复",
	"dns_failed":                    "域名解析失败（DNS），请求未能发出。常见于 VPN 或公司网络接管 DNS 的情况；浏览器能打开网页并不代表此处可以连接",
	"connect_failed":                "连接失败或超时，未收到任何响应",
	"server_error":                  "服务器错误（HTTP 5xx），稍后重试通常可恢复",
	"upstream_unreachable":          "无法连接所依赖的上游源（网易云音乐 / QQ 音乐），本轮未能查询",
	"daily_quota_exhausted":         "今日请求额度已用完",
}

// lyricSourceFailureText:code 对应的中文;空代码、不认识的代码是空串。
func lyricSourceFailureText(code string) string { return lyricSourceFailureTexts[code] }

// diagnosedLyricSourceFailure:source 此刻认得出的失败原因(FailureDiagnoser)的稳定代码,没接诊断或认不出时为空。
func diagnosedLyricSourceFailure(source string) string {
	if d, ok := lyricProviders().provider(source).(FailureDiagnoser); ok {
		return d.DiagnosedFailure()
	}
	return ""
}
