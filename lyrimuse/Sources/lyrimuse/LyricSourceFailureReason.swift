import Foundation

/// 引擎侧几个歌词源的"具体失败原因"诊断——两处消费:设置页「歌词来源」卡片的
/// 测试按钮(`LyricSourceTestService`/`SettingsView.sourceAccessoryTooltip`)、"联网搜索
/// 候选歌词"弹窗的"歌词源可用情况"明细(`LyricsSearchService`/`LyricsSearchSheet`)。
///
/// 从**自然语言文案**改成**稳定代码**:引擎那几个 `xxxSetLastFailureReason` 原来
/// 写的是硬编码中文句子,经共享 JSON 原样传到这里直接显示,绕开了这个仓库统一走的
/// `L10n.t()` 本地化机制。
/// 引擎只负责识别"是哪一种已知失败模式"、吐出一个稳定代码(见引擎侧
/// `lyricsourcefailure.go`),这里负责把代码翻成人话——两侧必须同步维护:引擎加一个
/// 新代码,这个 `switch` 也要补一个 case,漏了的后果是界面显示一串谁都看不懂的代码本身
/// (下面的兜底分支),比"忘了翻译"更难排查。
enum LyricSourceFailureReason {
    /// - resumeAt:`daily_quota_exhausted` 时这个源几点恢复,按本机时区、界面语言写成时刻;别的代码不看它。
    static func text(forCode code: String, resumeAt: Date?) -> String {
        if code == "daily_quota_exhausted", let resumeAt {
            return String(format: L10n.t("今日请求额度已用完，%@ 恢复"),
                          resumeAt.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: L10n.locale)))
        }
        return text(forCode: code)
    }

    static func text(forCode code: String) -> String {
        switch code {
        case "lyricfind_region_restricted":
            return L10n.t("YouTube Music 在当前网络所在地区不可用（地区限制，并非网络故障）")
        case "lyricfind_rejected":
            // LyricFind 这一路经 YouTube Music 检索,出事按管道写(09 章决策 306)。主机回了 401 / 403 / 451,之后任何一台主机正常答了引擎就清掉(引擎 ytmusicReportRejected)。
            return L10n.t("YouTube Music 拒绝了请求（可能被限流或所在地区被拦截），并非这首歌曲无歌词，稍后重试通常可恢复")
        case "lyricfind_endpoint_changed":
            // 搜歌、歌词页入口、取词有一个端点答了 200 却认不出形状(InnerTube 是私有接口),报的是接口变了,不是这首没词。
            return L10n.t("YouTube Music 的歌词接口返回了无法识别的内容（接口可能已变更），并非这首歌曲无歌词，通常将在后续版本中修复")
        case "netease_rate_limited":
            return L10n.t("网易云音乐接口限流（短时间内请求过多，code 405），并非网络故障")
        case "deezer_auth_failed":
            // Deezer 取词要先从 auth.deezer.com 换一张匿名 JWT(不需要账号),这一步没换到。
            // "这首歌没有歌词"是正常结果、不会报到这里来。 这个 case 曾经是 deezer_region_restricted,那是误判:
            // 当时走的旧接口对任何歌都回 "No lyrics id ... and country XX",换出口到别的
            // 国家照样如此,真因是那条接口废了,见 lyrimuse-engine/deezer.go 头注。
            return L10n.t("无法从 Deezer 获取匿名访问令牌（与歌曲是否有歌词无关，通常稍后重试即可恢复）")
        case "deezer_rejected":
            // Deezer 回了 401 / 403 / 451 或公开接口的拒绝(查无是正常应答,不会报到这里),之后任何一个接口正常答了引擎就清掉(引擎 deezerReportRejected)。
            return L10n.t("Deezer 拒绝了请求（可能被限流或所在地区被拦截），并非这首歌曲无歌词，稍后重试通常可恢复")
        case "deezer_endpoint_changed":
            // GraphQL 搜索答了 200、内容对不上我们认识的形状(网页客户端接口),报的是接口变了,不是这首没词。
            return L10n.t("Deezer 的搜索接口返回了无法识别的内容（接口可能已变更），并非这首歌曲无歌词，通常将在后续版本中修复")
        case "applemusic_not_connected":
            // 这一条不是故障:Apple Music 的歌词端点只认订阅用户的 media-user-token,
            // 用户还没在设置里连过账号时就是这个码。文案要指路,不要像别的码那样报"失败"。
            return L10n.t("尚未连接 Apple Music。可在「歌词来源」卡片底部点按「连接」登录（需要 Apple Music 订阅）")
        case "applemusic_token_rejected":
            // Apple 的令牌固定 6 个月且不发可续期令牌,到期只能重登一次。
            return L10n.t("Apple Music 的登录已过期或被吊销（有效期 6 个月，Apple 不提供自动续期），请在「歌词来源」卡片底部重新连接")
        case "applemusic_no_developer_token":
            return L10n.t("无法获取 Apple Music 接口的公共访问令牌（无法连接 music.apple.com），可能是网络问题，稍后重试通常可恢复")
        case "applemusic_rejected":
            // 曲库接口回了 401 / 403(排除了公共访问令牌的问题之后)或 451,取词端点回 451 也算,之后任何一个曲库接口正常答了引擎就清掉(引擎 applemusicCatalogGet)。
            return L10n.t("Apple Music 拒绝了请求（可能被限流或所在地区被拦截），并非这首歌曲无歌词，稍后重试通常可恢复")
        case "applemusic_endpoint_changed":
            // 搜索答了 200、应答里没有 results 或解不开,报的是接口变了,不是这首没词。
            return L10n.t("Apple Music 的搜索接口返回了无法识别的内容（接口可能已变更），并非这首歌曲无歌词，通常将在后续版本中修复")
        case "soda_endpoint_changed":
            // 这一条报的是**接口本身变了**,不是"这首歌没词"。汽水的取词走的是给搜索
            // 引擎爬的 SEO 端点、不是稳定契约(同一客户端的 PC 接口已经整个下线过一次),
            // 所以它改了形状要能说出来,而不是退化成"汽水一直没有歌词"。
            // 另外两种结局都不会走到这里:曲库里有这首歌但没给词(正常结果)、这首没用汽水
            // 放过所以取不到曲目 id(这一路的常态)。
            return L10n.t("汽水音乐的歌词接口返回了无法识别的内容（接口可能已变更），并非这首歌曲无歌词，通常将在后续版本中修复")
        case "zing_signature_rejected":
            // Zing MP3 把内置的几组接口签名密钥全拒了,多半是网页版升级换了密钥,要跟着改引擎 zing.go 的 zingKeys。
            return L10n.t("Zing MP3 拒绝了内置的接口签名（网页版可能已升级），并非这首歌曲无歌词，通常将在后续版本中修复")
        case "zing_rejected":
            // Zing MP3 回了 401 / 403 / 451、不是 JSON 的应答或别的错误码(每个进程头一次的 -201 换上会话 cookie 重发,不会报到这里),之后任何一次正常答了引擎就清掉(引擎 zingfailure.go)。
            return L10n.t("Zing MP3 拒绝了请求（可能被限流或所在地区被拦截），并非这首歌曲无歌词，稍后重试通常可恢复")
        case "zing_endpoint_changed":
            // 答了 200、JSON 里没有 err 或 data 对不上我们认识的形状(网页端接口),要跟着改引擎 zing.go 才好,不是这首没词。
            return L10n.t("Zing MP3 的接口返回了无法识别的内容（接口可能已变更），并非这首歌曲无歌词，通常将在后续版本中修复")
        case "qq_rejected":
            // QQ 音乐某个接口回了 200、应答体里却是拒绝码(不是查无),之后任何一个接口正常答了引擎就清掉(引擎 qqReportRejected)。
            return L10n.t("QQ 音乐的接口拒绝了请求（可能被限流或风控），并非这首歌曲无歌词，稍后重试通常可恢复")
        case "kugou_rejected":
            // 酷狗回了 401 / 403 / 451 或应答体里的拒绝码(查无是正常应答,不会报到这里),之后任何一个接口正常答了引擎就清掉(引擎 kugouReportRejected)。
            return L10n.t("酷狗音乐拒绝了请求（可能被限流或风控），并非这首歌曲无歌词，稍后重试通常可恢复")
        case "kuwo_rejected":
            // 酷我回了 401 / 403 / 451 或 getlyric 应答体的拒绝码(查无是正常应答,不会报到这里),之后任何一个接口正常答了引擎就清掉(引擎 kuwoReportRejected)。
            return L10n.t("酷我音乐拒绝了请求（可能被限流或风控），并非这首歌曲无歌词，稍后重试通常可恢复")
        case "migu_rejected":
            // 咪咕回了 401 / 403 / 451 或搜索应答体的拒绝码(查无是正常应答,不会报到这里),之后任何一个接口正常答了引擎就清掉(引擎 miguReportRejected)。
            return L10n.t("咪咕音乐拒绝了请求（可能被限流或风控），并非这首歌曲无歌词，稍后重试通常可恢复")
        case "lrclib_rejected":
            // LRCLIB 回了 401 / 403 / 451(没收录是 404,不会报到这里),之后任何一次请求正常答了引擎就清掉(引擎 lrclibRequest)。
            return L10n.t("LRCLIB 拒绝了请求（可能是所在网络或地区被拦截），并非这首歌曲无歌词")
        case "amll_rejected":
            // amll-ttml-db 的镜像、AMLL 官方接口或索引下载回了 401 / 403 / 451(库里没有是 404,不会报到这里),之后任何一处正常答了引擎就清掉(引擎 amllReportRejected)。
            return L10n.t("AMLL 拒绝了请求（可能是所在网络或地区被拦截），并非这首歌曲无歌词")
        case "petitlyrics_rejected":
            // PetitLyrics 回了 401 / 403 / 451 或应答里的错误码(查无是正常应答,不会报到这里),之后任何一次正常答了引擎就清掉(引擎 petitReportRejected)。
            return L10n.t("PetitLyrics 拒绝了请求（可能被限流或所在地区被拦截），并非这首歌曲无歌词，稍后重试通常可恢复")
        case "petitlyrics_endpoint_changed":
            // 借来的几组客户端编号全被作废,或应答解不开、没有状态码:都要跟着改引擎 petitlyrics.go 才好,不是这首没词。
            return L10n.t("PetitLyrics 不再接受内置的访问编号或返回了无法识别的内容（接口可能已变更），并非这首歌曲无歌词，通常将在后续版本中修复")
        case "vibe_rejected":
            // VIBE 的搜索或取词回了 401 / 403 / 451(取词 403 带 NO_PERMISSON 是 19 禁、算答了没有,不会报到这里),之后任何一次正常答了引擎就清掉(引擎 vibeReportRejected)。
            return L10n.t("VIBE 拒绝了请求（可能被限流或所在地区被拦截），并非这首歌曲无歌词，稍后重试通常可恢复")
        case "vibe_endpoint_changed":
            // 搜索或取词答了 200、内容对不上我们认识的形状(网页端接口),要跟着改引擎 vibe.go 才好,不是这首没词。
            return L10n.t("VIBE 的接口返回了无法识别的内容（接口可能已变更），并非这首歌曲无歌词，通常将在后续版本中修复")
        case "genie_rejected":
            // Genie 的搜索或取词回了 401 / 403 / 451,或 200 却是空应答体、网页,之后任何一次正常答了引擎就清掉(引擎 genieReportRejected)。
            return L10n.t("Genie 拒绝了请求（可能被限流或所在地区被拦截），并非这首歌曲无歌词，稍后重试通常可恢复")
        case "genie_endpoint_changed":
            // 搜索或取词答了 200、内容对不上我们认识的形状(App 端接口),要跟着改引擎 genie.go 才好,不是这首没词。
            return L10n.t("Genie 的接口返回了无法识别的内容（接口可能已变更），并非这首歌曲无歌词，通常将在后续版本中修复")
        case "megalobiz_rejected":
            // Megalobiz 的搜索或取词回了 401 / 403 / 451,或 200 却是空应答体、网页(人机验证页),之后任何一次正常答了引擎就清掉(引擎 megalobizReportRejected)。
            return L10n.t("Megalobiz 拒绝了请求（可能被限流或所在地区被拦截），并非这首歌曲无歌词，稍后重试通常可恢复")
        case "megalobiz_endpoint_changed":
            // 搜索或取词答了 200、内容对不上我们认识的形状(公开接口),要跟着改引擎 megalobiz.go 才好,不是这首没词。
            return L10n.t("Megalobiz 的接口返回了无法识别的内容（接口可能已变更），并非这首歌曲无歌词，通常将在后续版本中修复")
        case "betterlyrics_rejected":
            // Better Lyrics 回了 403 / 451,或 200 却是空应答体、网页;401(缓存里没有)不算。之后任何一次正常答了引擎就清掉(引擎 betterLyricsReportRejected)。
            return L10n.t("Better Lyrics 拒绝了请求（可能被限流或所在地区被拦截），并非这首歌曲无歌词，稍后重试通常可恢复")
        case "betterlyrics_endpoint_changed":
            // 答了 200、内容对不上我们认识的形状(公开接口),要跟着改引擎 betterlyrics.go 才好,不是这首没词。
            return L10n.t("Better Lyrics 的接口返回了无法识别的内容（接口可能已变更），并非这首歌曲无歌词，通常将在后续版本中修复")
        case "unison_rejected":
            // Unison 回了 401 / 403 / 451,或 200 却是空应答体、网页。之后任何一次正常答了引擎就清掉(引擎 unisonReportRejected)。
            return L10n.t("Unison 拒绝了请求（可能被限流或所在地区被拦截），并非这首歌曲无歌词，稍后重试通常可恢复")
        case "unison_endpoint_changed":
            // 答了 200、内容对不上我们认识的形状(公开接口),要跟着改引擎 unison.go 才好,不是这首没词。
            return L10n.t("Unison 的接口返回了无法识别的内容（接口可能已变更），并非这首歌曲无歌词，通常将在后续版本中修复")
        // 下面四个是传输层通用代码(引擎侧 sourcebreaker.go 最后一节的
        // classifyLyricSourceTransportFailure + searchcli.go 派生的 upstream_unreachable),任何源都
        // 可能出现,含义是"这一轮该源一个 HTTP 响应都没拿到 / 根本没法查"——跟"曲库里确实
        // 没有这首歌"是两回事,不能把"连不上"报成"没收录"。这四个只在具体代码(上面那些)都没命中时才会出现,
        // 见 searchcli.go 的 lyricSourceFailureReasons。
        case "dns_failed":
            return L10n.t("域名解析失败（DNS），请求未能发出。常见于 VPN 或公司网络接管 DNS 的情况；浏览器能打开网页并不代表此处可以连接")
        case "connect_failed":
            // 刻意**不**说"域名能解析":DNS 挂住被 Client.Timeout 掐断时引擎靠 httptrace 才能
            // 认出来,复用连接 / DoH 自定义拨号那两条路拿不到轨迹,这一档兜的是"DNS 之外的一切"。
            return L10n.t("连接失败或超时，未收到任何响应")
        case "server_error":
            return L10n.t("服务器错误（HTTP 5xx），稍后重试通常可恢复")
        case "upstream_unreachable":
            // 目前只有 AMLL 会报:它不发搜索请求,按曲目 ID 取词、按 ISRC / 歌名只在本地索引里找;索引不在手、
            // 网易云 / QQ 又都连不上时它一个请求都没发 —— 不是"查过了没有",是"没法查"。
            return L10n.t("无法连接所依赖的上游源（网易云音乐 / QQ 音乐），本轮未能查询")
        // 下面两个是 test-lyric-sources 自己的通用兜底,只有设置页那颗测试按钮会用到
        // (「联网搜索候选歌词」弹窗走的是 lyricSourceFailureReasons,只会吐上面那些代码,
        // 查不到就是 nil、不落到这里)。
        case "no_response":
            return L10n.t("两首探测曲均无响应，该源目前可能不可用")
        case "network_down":
            return L10n.t("网络请求全部失败（DNS / 连接问题），本轮探测未能执行")
        // 下面三个只来自自定义来源(plugin:<id>),引擎 lyrictwostage.go 的 twoStageFailure*,见 09 章「歌词源插件」。
        case "plugin_needs_setup":
            return L10n.t("脚本尚未完成配置（地址或令牌），请按脚本说明填写")
        case "plugin_auth_failed":
            return L10n.t("服务拒绝了脚本的凭据，请检查令牌或账号")
        case "plugin_error":
            return L10n.t("脚本运行出错，本次未能查询，可在「实验室 › 自定义歌词来源」中测试")
        case "daily_quota_exhausted":
            // 这个源用完了每日额度,引擎停到重置时刻、这一轮没问它,不是源坏了(引擎 sourcedayquota.go)。
            // 带了恢复时刻的走 text(forCode:resumeAt:)。
            return L10n.t("今日请求额度已用完")
        default:
            // 理论不该发生(引擎只会吐上面几个已知代码)——原样显示代码本身,
            // 好过静默吞掉或崩溃,至少排查时能看出"两侧哪个漏了同步"。
            return code
        }
    }
}
