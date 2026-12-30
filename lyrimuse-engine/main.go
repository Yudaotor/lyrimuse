// Command lyrimuse-engine is the Lyrimuse background process. It follows the playback state that the
// Lyrimuse app writes, resolves lyrics, artwork and platform links for what is playing, and
// submits listens to ListenBrainz and Last.fm. It also runs the one-off subcommands the app
// calls, such as search-lyrics.
package main

import (
	"context"
	"flag"
	"fmt"
	_ "image/jpeg" // 注册 JPEG 解码器
	_ "image/png"  // 网易云取色缩略图有时是 PNG(content-type 却谎报 jpg)
	"log"
	"os"
	"os/signal"
	"path/filepath"
	"syscall"
	"time"
)

// clientVersion 是这份引擎自报的版本号——`lyrimuse-engine version` 子命令、
// ListenBrainz 的 submission_client_version、以及 musicbrainz/lrclib 两处 User-Agent
// 都用它。
//
// **构建时由 -ldflags 注入,不要在这里手写版本号**。两个构建脚本都注入同一个值:
// lyrimuse/build.sh(打包 App 时构建这份引擎,CI 发版也走它)和
// lyrimuse-engine/build.sh(本地只重建引擎时用),注入的都是跟 App 的
// CFBundleShortVersionString **同一个来源**的版本号(LYRIMUSE_VERSION 环境变量,
// 没有就取最近一个 git tag)。手写的话两个本该同源的版本号一个自动一个手动,靠人发版时
// 记得改,漏一次 User-Agent / ListenBrainz submission_client 就谎报一整个发布周期。
//
// **必须是 var,不能是 const** —— Go 的 `-ldflags -X` 只能写 var,对 const
// **静默失败**:构建照样 exit 0、不报错不警告,而值原封不动
// (`go build -ldflags "-X main.clientVersion=9.9.9"` 之后 `lyrimuse-engine version`
// 仍然打印旧值)。`versioninjection_test.go` 有一条断言专门钉住这件事。
//
// 默认值 "dev" 是**故意选的一眼假值**,不是占位版本号:裸 `go build`/`go test` 出来的
// 二进制会自报 dev,一眼看出"这不是发布构建"。别写成某个具体版本号 —— 一个看起来完全
// 正常、实际早就过时的版本号,没有任何人会起疑。(同一条原则见 lyrimuse/build.sh 里
// APP_VERSION 退到 0.0.0 那段注释。)
var clientVersion = "dev"

const (
	// 配置目录/文件名前缀/User-Agent/ListenBrainz submission_client 全部由它派生。
	// 不兼容项目旧名(applemusic-nowplaying)下的路径,不写自动迁移。
	clientName = "lyrimuse"

	pollInterval      = 5 * time.Second
	playingNowRefresh = 60 * time.Second
	// 重锚(拖进度、睡醒)触发的 playing_now 离上一次至少隔这么久;播放器进度来回抖、几乎每拍都判成重锚时不每拍发。
	// 见 13 章决策 17。
	playingNowReanchorGap = 30 * time.Second
	// 未缓存新歌:开播时挂起首条 playing_now,最多等这么久让 enrich 解析出歌词再发
	// (LB 只认换曲那条,歌词须在首条;enrichNotify 通常更早触发)。
	pnPendingMax = 8 * time.Second
	// 连续读空(nullStreak≥3:App 状态不可用、或 App 报没在放)会被当作"停播"清空当前曲目、终结 session；
	// 若这其实只是短暂中断(比如 App 重启、更新)、同一首歌很快又重新读到,在这个宽限期内续接旧 session
	// (而非清零重开),避免一次连续收听被切成两段、各自达到阈值后向 LB 提交两条 listen。
	nullResumeGraceWindow = 60 * time.Second
	// nullClearMinWait:连续读空至少持续这么久才当停播(见 poller.nullSince)。两个 ticker 间隔再让出一秒,
	// 正常节奏下第三拍读空恰好满足,不会因为定时器的毫秒级抖动被推迟到第四拍。
	nullClearMinWait = 2*pollInterval - time.Second
	submitTimeout    = 15 * time.Second
	// exitMirrorWait:退出兜底最后等后台 Last.fm 写入收尾的时限(见 run() 的 ctx.Done 分支)。
	exitMirrorWait = 4 * time.Second
	// 单次提交超时：playing_now 失败无妨(≤playingNowRefresh 会再发)，快超时保持 poll 循环
	// 灵敏(暂停/切歌能及时反映)；single(完成收听)丢了就永久少一条，用更长超时并重试。
	playingNowTimeout = 8 * time.Second
	singleTimeout     = 12 * time.Second
	singleMaxTries    = 2
	// Ignore accrual gaps larger than this (sleep, stream restarts).
	maxAccrualGapSecs = 60.0
	// Standard scrobble rule: half the track or 4 minutes, whichever is less.
	listenCapSecs = 240.0
	// Tracks shorter than this are not submitted as listens unless the user opts in
	// (features().ScrobbleShortTracks for Last.fm, ListenBrainzShortTracks for ListenBrainz;
	// see tooShortForLastfm / tooShortForLB in poller.go). Last.fm's
	// scrobbling guidelines: "The track must be longer than 30 seconds."
	minTrackSecs = 30.0
	// LB rejects any single listen larger than 10240 bytes. Lyrics (esp. word-level
	// yrc) are the only large fields; cap their combined size well under that, with
	// room left for cover/links/progress + JSON overhead.
	lyricBudgetBytes = 8000
)

func main() {
	// 日志出口最先装(logsink.go),在任何子命令分流之前 —— 子命令各自 loadConfig、不走
	// 下面的主流程,漏了它们同样会把 api_key 写进日志。时间戳(UTC、带 Z,跟 App 侧 os.Logger
	// 的 +0000 对得上表)/ 等级 / 脱敏 / 重复折叠 / 轮转全在那条链上(slog 桥接,log 包自己
	// 不打时间前缀)。常驻模式写自己打开的日志文件,子命令写 stderr。
	installLogSink(isDaemonInvocation(os.Args))
	ensureCacheDir()
	// `lyrimuse-engine version`:一次性子命令,只打印 clientVersion 就退出——App 侧设置页
	// "后台采集服务"卡片靠它检测"App 本体版本"跟"实际打包进这份 App 的引擎版本"
	// 是否一致。这是唯一能让用户/开发者看见两者不一致的地方(版本号注入失效、或 App 里
	// 打包了旧引擎)。跟 search-lyrics 一样,检查要放在 flag.Parse() 之前。
	if len(os.Args) > 1 && os.Args[1] == "version" {
		fmt.Println(clientVersion)
		return
	}
	// `lyrimuse-engine search-lyrics ...`:一次性子命令,App 的「歌词管理」窗口靠
	// Process 调用它来手动重新搜索候选歌词(见 searchcli.go)——检查放在 flag.Parse()
	// 之前,不然位置参数 "search-lyrics" 会被当成未知 flag 报错。
	if len(os.Args) > 1 && os.Args[1] == "search-lyrics" {
		runSearchLyricsCLI(os.Args[2:])
		return
	}
	// `lyrimuse-engine plugin-validate <文件>`:安装歌词源插件之前核对它的清单、在沙箱里加载一次(见 pluginvalidatecli.go)。
	if len(os.Args) > 1 && os.Args[1] == "plugin-validate" {
		pluginToolMain(runPluginValidateCLI, os.Args[2:])
		return
	}
	// `lyrimuse-engine plugin-test <文件或已装的插件 id>`:拿一首歌把一个歌词源插件完整问一遍(见 plugintestcli.go)。
	if len(os.Args) > 1 && os.Args[1] == "plugin-test" {
		pluginToolMain(runPluginTestCLI, os.Args[2:])
		return
	}
	// `lyrimuse-engine plugin-sign`:歌词源插件的作者生成签名密钥、给脚本签名(见 pluginsigncli.go)。
	if len(os.Args) > 1 && os.Args[1] == "plugin-sign" {
		pluginToolMain(runPluginSignCLI, os.Args[2:])
		return
	}
	// `lyrimuse-engine plan-lyrics-import`:歌词管理「导入歌词文件夹…」的预览清单(见 importbatch.go)。
	if len(os.Args) > 1 && os.Args[1] == "plan-lyrics-import" {
		runPlanLyricsImportCLI(os.Args[2:])
		return
	}
	// `lyrimuse-engine parse-lyrics-files`:「搜索候选歌词」面板导入歌词文件时解析成一条候选(见 importlyrics.go)。
	if len(os.Args) > 1 && os.Args[1] == "parse-lyrics-files" {
		runParseLyricsFilesCLI(os.Args[2:])
		return
	}
	// `lyrimuse-engine artist-avatars ...`:同 search-lyrics 的形态,给 Last.fm 信息页解析
	// 歌手头像(见 avatarcli.go)。
	if len(os.Args) > 1 && os.Args[1] == "artist-avatars" {
		runArtistAvatarsCLI(os.Args[2:])
		return
	}
	// `lyrimuse-engine spotify-artist-bio <歌手 ID>`:Spotify 本机缓存里的歌手简介,给 App 的歌手简介卡(见 spotifyartistbio.go)。
	if len(os.Args) > 1 && os.Args[1] == "spotify-artist-bio" {
		runSpotifyArtistBioCLI(os.Args[2:])
		return
	}
	// `lyrimuse-engine backfill-lastfm [-dry-run]`:把本地收听日志里还没提交过的收听补到
	// Last.fm(见 backfillcli.go / backfill.go)。跟上面几个一样是一次性子命令。
	if len(os.Args) > 1 && os.Args[1] == "backfill-lastfm" {
		runBackfillLastfmCLI(os.Args[2:])
		return
	}
	// `lyrimuse-engine backfill-listenbrainz [-dry-run]`:把本地收听日志里 ListenBrainz 还没有的收听按 import 补交
	// (见 lbbackfillcli.go / lbbackfill.go)。一次性子命令。
	if len(os.Args) > 1 && os.Args[1] == "backfill-listenbrainz" {
		runBackfillListenBrainzCLI(os.Args[2:])
		return
	}
	// `lyrimuse-engine sync-listens -dir lfm2lb|lb2lfm [-dry-run]`:Last.fm 与 ListenBrainz 之间补「只在对面有」的收听
	// (见 listensynccli.go / listensync.go)。一次性子命令。
	if len(os.Args) > 1 && os.Args[1] == "sync-listens" {
		runSyncListensCLI(os.Args[2:])
		return
	}
	// `lyrimuse-engine delete-listen -uts <秒>`:从本地收听日志里整条删掉指定记录(见 deletelistencli.go),命令行手工用。
	if len(os.Args) > 1 && os.Args[1] == "delete-listen" {
		runDeleteListenCLI(os.Args[2:])
		return
	}
	// `lyrimuse-engine dismiss-listen -service lastfm|listenbrainz -uts <秒>`:待补清单上的删除,只对那一边生效
	// (见 dismisslistencli.go)。
	if len(os.Args) > 1 && os.Args[1] == "dismiss-listen" {
		runDismissListenCLI(os.Args[2:])
		return
	}
	// `lyrimuse-engine healthcheck [-json] [-local-only] [-probe-timeout 10s]`:一次性诊断"歌词为什么不出来"
	// (见 healthcheckcli.go)。跟上面几个一样,不进入常驻循环。
	if len(os.Args) > 1 && os.Args[1] == "healthcheck" {
		runHealthcheckCLI(os.Args[2:])
		return
	}
	// `lyrimuse-engine test-lyric-sources [-source <name>]`:逐个歌词源探测可用性,边测边出
	// NDJSON 结果,给设置页"歌词来源"卡片的测试按钮用(见 testlyricsourcescli.go)。跟
	// healthcheck 同一套探测逻辑,输出形状不同(一个源一行,不是一次性整份报告)。
	if len(os.Args) > 1 && os.Args[1] == "test-lyric-sources" {
		runTestLyricSourcesCLI(os.Args[2:])
		return
	}
	// `lyrimuse-engine test-translation-service`:标准输入给服务和密钥,试翻一句(见 testtranslationcli.go)。
	if len(os.Args) > 1 && os.Args[1] == "test-translation-service" {
		runTestTranslationCLI()
		return
	}
	// `lyrimuse-engine list-llm-models`:标准输入给大模型的地址和密钥,回能选的模型名(见 translate_llm_models.go)。
	if len(os.Args) > 1 && os.Args[1] == "list-llm-models" {
		runListLLMModelsCLI()
		return
	}
	// `lyrimuse-engine top-artists ...`:合并同名歌手后的 Top 榜(见 topartistscli.go)。
	if len(os.Args) > 1 && os.Args[1] == "top-artists" {
		runTopArtistsCLI(os.Args[2:])
		return
	}
	// `lyrimuse-engine artist-tracks -period P <歌手名>...`:歌手榜展开行里每位歌手听得最多的歌(见 artisttracks.go)。
	if len(os.Args) > 1 && os.Args[1] == "artist-tracks" {
		runArtistTracksCLI(os.Args[2:])
		return
	}
	// `lyrimuse-engine apply-enrich-edit <请求文件>`:后台服务没在跑时,App 用它执行一份歌词缓存改动
	// (见 enrichedit.go)。
	if len(os.Args) > 1 && os.Args[1] == "apply-enrich-edit" {
		runApplyEnrichEditCLI(os.Args[2:])
		return
	}
	// `lyrimuse-engine kuwo-favorite -title <歌名> -artist <歌手>`:酷我当前这首在不在「我喜欢听」,App 的喜欢键读它
	// (见 kuwofavorite.go)。
	if len(os.Args) > 1 && os.Args[1] == "kuwo-favorite" {
		runKuwoFavoriteCLI(os.Args[2:])
		return
	}
	// `lyrimuse-engine outbound-preview [-cover-source <源名>] [-lyrics-source <源名>]`:按给的来源名印出要发给 ListenBrainz
	// 的请求体和推给网页中继的状态,不读缓存、不联网(见 outboundpreview.go)。
	if len(os.Args) > 1 && os.Args[1] == "outbound-preview" {
		runOutboundPreviewCLI(os.Args[2:])
		return
	}
	// `lyrimuse-engine translate-lyrics -file x.lrc [-target ja] [-without google,on-device] [-bergamot] [-on-device-only]`:
	// 把一份歌词按机翻链翻一遍,不碰缓存(见 translatecli.go)。
	if len(os.Args) > 1 && os.Args[1] == "translate-lyrics" {
		runTranslateLyricsCLI(os.Args[2:])
		return
	}
	// 开发者手动跑的存量修数据子命令只在带 devtools 构建标签时才有(见 devtools.go)。
	if len(os.Args) > 1 {
		if run, ok := devSubcommands[os.Args[1]]; ok {
			run(os.Args[2:])
			return
		}
	}
	// 数据目录的选法见 paths.go 的 configDir(),环境变量 LYRIMUSE_CONFIG_DIR 优先。
	defaultConfigDir := configDir()
	if defaultConfigDir == "" {
		fatalExit(exitReasonHomeDirUnresolved, "cannot resolve home directory and LYRIMUSE_CONFIG_DIR is unset")
	}
	cfgPath := flag.String("config", filepath.Join(defaultConfigDir, "config.json"), "config file path")
	dryRun := flag.Bool("dry-run", false, "log submissions instead of calling ListenBrainz")
	flag.Parse()
	// -config 指到别处时让 configDir() 跟过去,两套落盘口径才一致(见 alignConfigDirWithFlag)。
	alignConfigDirWithFlag(*cfgPath, defaultConfigDir)

	// 热重读的基线取**读之前**的 stat(见 setLiveConfigAt):读完到登记之间还要跑完整串启动迁移。
	cfgBaseline, _ := os.Stat(*cfgPath)
	cfg, err := loadConfig(*cfgPath)
	if err != nil {
		// 走到这儿只剩"文件在但读不出来"(权限/IO)一种情况——内容有问题已经在
		// loadConfig 里降级成 loadIssues 了,不打死进程。见 loadConfig 的注释:
		// KeepAlive 下 Fatal 等于崩溃循环,而核心功能根本不需要配置。
		fatalExit(exitReasonConfigUnreadable, "err=%v", err)
	}
	// 等级要在配置读出来之后才知道;之前那几行(启动 / 轮转提示)按默认 info 打,没有损失。
	applyLogLevel(cfg.LogLevel)
	for _, issue := range cfg.loadIssues {
		// 这条要显眼:配置没有完整生效,但服务照常在跑,用户看到的是"某个功能不工作"
		// 而不是"服务挂了",没有这行日志就无从下手。
		log.Printf("config: %s", issue)
	}
	// listenbrainz_token 是可选的:没填也能正常启动,只是不会提交到 ListenBrainz(见
	// lbClient.submit 里的空 token 直接跳过网络调用)——读 App 的播放状态、歌词/封面
	// 解析、写本地缓存(悬浮歌词要用的那份)全都照常工作,不依赖这个 token。
	if cfg.Token == "" {
		log.Printf("no listenbrainz_token configured: ListenBrainz submission disabled, running locally only (playback tracking and lyrics/cover enrichment still work)")
	}
	// 常驻路径才加单实例锁(上面的一次性子命令都在更早的分支里 return 了,不受影响)。
	// 拿不到锁说明已有实例在跑:退出码 0,launchd 的 KeepAlive 会按自己的节流重试,
	// 等旧实例真退了再接管。
	if !acquireSingleInstanceLock(filepath.Dir(*cfgPath)) {
		logExit(exitReasonAlreadyRunning, "another engine instance holds the lock; exiting so shared caches are not clobbered, launchd KeepAlive will retry")
		os.Exit(0)
	}
	// 日志轮转等拿到锁之后才放开(见 installLogSink):没拿到锁的那个实例只追加几行就退出,不去动正在用的那份。
	releaseLogRotation()
	// 本地缓存可读性:设置页 / 引导页「完全磁盘访问」与「歌词来源」锁的数据源,由引擎独家
	// 发布(见 localcachefs.go)。必须在拿到单实例锁之后(设路径会删掉旧文件)、下面那串耗时的
	// 启动迁移之前 —— 重启后台服务之后界面等的就是这份结论。
	setLocalCacheAccessPath(configFilePath(clientName + "-local-cache-access.json"))
	probeLocalCacheAccess()
	// App 的设置写这份共享文件(features),放在 loadEnrichCache 之前——下面读
	// features().LyricsDir 要用到。改了不用重启,见下面 setFeaturesPathAt。
	featureFlagsPath := filepath.Join(filepath.Dir(*cfgPath), clientName+"-features.json")
	featuresBaseline, _ := os.Stat(featureFlagsPath)
	setFeatures(loadFeatureFlags(featureFlagsPath))
	// 改设置不用重启:登记这个路径之后,features() 会按 mtime 自己重读(featuresreload.go)。
	// 只有常驻进程登记 —— 上面那些一次性 CLI 子命令都在更早的分支里 return 了,它们不长跑、
	// 没有"中途被改"这回事,不登记就一次盘都不探。
	//
	// lyrics_dir 换了要搬一次家(导入新目录 + 整份导出),那一步等下面的启动迁移跑完才放开,
	// 见 lyricsdirswitch.go 的 enableLyricsDirSwitch。
	setFeaturesPathAt(featureFlagsPath, featuresBaseline)
	// 这两项各自还做一份按键的 mtime 重读,跟 features() 的整体重读读的是同一个文件,结论必然一致。
	setLastfmExcludePath(featureFlagsPath)
	setLyricSourcesPath(featureFlagsPath)
	// 回收目标降到 GOGC=50(gctune.go),赶在加载缓存之前:加载那一下的临时分配最多。
	tuneDaemonGC()
	warmDaemonThreads(daemonWarmThreads)
	// 曲目元信息缓存落盘在 config 同目录，重启后不重解析同一首歌。
	evictBodiesWhileLoading() // 补回的正文读完就只留位置,见 bodytext.go
	loadEnrichCache(filepath.Join(filepath.Dir(*cfgPath), clientName+"-enrich-cache.json"))
	// 按歌手(不是按曲目)缓存的 MusicBrainz 中文别名查询结果,同目录下单独一份文件——
	// 见 musicbrainz.go 顶部注释。
	// 下面这一串辅助缓存载入完合成一行日志,见 cacheload.go。
	beginCacheLoadBatch(filepath.Dir(*cfgPath))
	loadArtistAliasCache(cacheFilePath(clientName + "-artist-alias-cache.json"))
	artistAliasRecheckPath = cacheFilePath(clientName + "-artist-alias-recheck.json")
	// 用户校准过歌词时间轴的曲目名单(App 侧写、这边只读),见 lyricspins.go。刻意不在
	// 这里读一次就完 —— lyricsPinned 每次按 mtime 自己判断要不要重读。
	lyricsPinsPath = filepath.Join(filepath.Dir(*cfgPath), clientName+"-lyrics-pins.json")
	// MB 主名(本名 与 艺名)那份缓存,见 musicBrainzPrimaryArtistName。
	loadMBPrimaryNameCache(cacheFilePath(clientName + "-artist-primary-cache.json"))
	// Apple 目录曲目 ID → 权威元数据。ID 是不变映射,这份缓存永久有效、只落盘查到了的
	// 条目,见 applecatalog.go。
	loadAppleCatalogCache(filepath.Join(filepath.Dir(*cfgPath), clientName+"-apple-catalog-cache.json"))
	loadMotionCoverCache(cacheFilePath(clientName + "-motion-cover-cache.json"))
	// "艺人|专辑" → Apple 各商店曲目署名,见 appleStorefrontArtistIdentities。
	loadAppleStorefrontArtistCache(cacheFilePath(clientName + "-apple-storefront-artist-cache.json"))
	// "艺人|专辑|曲名" → 这一条录音在原产地商店的曲名,见 appleStorefrontCanonicalTitle。
	loadAppleStorefrontTitleCache(cacheFilePath(clientName + "-apple-storefront-title-cache.json"))
	// 播放器没报专辑名时从 Apple 目录反查到的专辑(key = 署名|曲名|整秒时长),见 albumhint.go appleAlbumHint。
	loadAppleAlbumHintCache(cacheFilePath(clientName + "-apple-album-hint-cache.json"))
	// 按歌手缓存的 QQ 音乐歌手搜索建议结果,见 qq.go 的 qqArtistCanonicalName。
	loadQQArtistNameCache(cacheFilePath(clientName + "-qq-artist-name-cache.json"))
	// 汽水音频缓存库里的曲目 id → 按 id 问来的曲目信息,见 sodatrackmeta.go。
	loadSodaTrackMeta(cacheFilePath(clientName + "-soda-track-cache.json"))
	// 歌手身份缓存(mbid+中文名),给 Top 歌手榜归并当第三合并信号——见 musicbrainz.go
	// mbArtistIdentity 注释。与 top-artists CLI 共用同一份文件。
	loadArtistIdentityCache(cacheFilePath(clientName + "-artist-identity-cache.json"))
	loadPlatformPagesCache(cacheFilePath(clientName + "-platform-pages-cache.json"))
	// 「歌手来自哪里」的汇总与歌手 mbid → 国家代码,见 artistregions.go。
	loadArtistRegionsCache(cacheFilePath(clientName + "-artist-regions.json"))
	endCacheLoadBatch()
	// 启动期存量迁移的「已完成水位」(startupmigration.go)。必须在下面那串迁移之前载入。
	loadMigrationState(filepath.Join(filepath.Dir(*cfgPath), clientName+"-migrations.json"))
	// 歌词部分(lyrics/lyrics_tr/lyrics_roma/lyrics_yrc/lyrics_source/manual_lyrics)以
	// lyrics/ 文件夹为权威源,不只是 enrichCache 的只读存档——顺序很重要:先
	// importLyricsFromFiles() 用文件夹内容覆盖刚从 JSON 缓存加载出来的内存态(文件
	// 永远赢),再 exportLyricsFiles() 把"刚被覆盖生效的内容"重新导出一遍,让磁盘
	// 文件立刻互相对齐(老版本导出的无头文件、或者刚发生的"删除文件=删条目"调和结果,
	// 都会在这一轮里落定)。desktop-lyrics 那边"歌词管理"手动编辑/删除后 kickstart
	// 重启引擎,走的也是这同一条启动路径,不用在 Swift 侧另外实现一遍调和逻辑。
	// 这是固定行为,不可关闭。
	// 文件夹位置可以在"歌词"设置分类里自定义(lyrics_dir),留空则落到 config.json 同
	// 目录下的默认 lyrics/ 子目录——切换新文件夹后不会自动搬运旧文件夹里已有的文件,
	// 只从这一刻起只认新位置读写。
	defaultLyricsDir = filepath.Join(filepath.Dir(*cfgPath), "lyrics")
	setLyricsDir(resolveLyricsDir(features().LyricsDir))
	// 设备直送封面(deviceartwork.go)落盘目录——跟 lyrics/ 平级,不跟着 lyrics_dir 这个
	// 用户可改的设置走:那个设置管的是"歌词权威源放哪",封面缓存是内部实现细节,不需要
	// 暴露成一项用户配置。
	deviceArtworkDir = filepath.Join(filepath.Dir(*cfgPath), "artwork")
	// 这些设备封面同时要托管到状态中继上,否则推给网页/ListenBrainz 的是别的机器
	// 根本读不到的 file:// 本地路径,网页上就会没有封面。
	// 复用 /push 那套地址与令牌 —— 是同一个中继、同一份认证。见 artworkrelay.go 头注。
	// 同一个地址也决定网页取色那些只为网页算的东西要不要算,见 relay.go 的 webRelayURL 头注。
	setStateRelay(cfg.StateRelayURL, cfg.StateRelayToken)
	// 从这里到 exportLyricsFiles 的一整段是**同步**的,跑在打出 "starting" 之前 —— 这段没跑完,
	// 引擎根本还没开始盯播放,用户那边是"重启后歌词迟迟不出来"(缓存大的机器冷启动要几十秒)。
	// 所以每一步都计时,超过 300ms 的打一行;最贵的那道(migrateLyricTimelines)另外带了水位闸,
	// 跑过一遍就跳过,见 startupmigration.go。
	startupStep := func(name string, fn func()) {
		s := time.Now()
		fn()
		if d := time.Since(s); d >= 300*time.Millisecond {
			log.Printf("startup: %s took %s", name, d.Round(10*time.Millisecond))
		}
	}
	// 「配置搬家」带过来的决策数据(enrich 缓存的非歌词字段),见 enrichrestore.go 头注。
	// 位置有三条硬约束:要在 loadEnrichCache 之后(要有 enrichPath 才落得了盘)、
	// migrateEnrichKeys 之前(备份里的 key 是导出那台机器当时的写法,得跟着一起归一化)、
	// importLyricsFromFiles 之前(那一步负责让 lyrics/ 文件族赢下六个歌词字段)。
	// 绝大多数启动这个文件不存在,直接早退,零成本。
	// 搬家带来的是**别的机器**导出的数据,可能停在更早的形态 —— 采纳到东西就作废水位,
	// 让下面那些存量迁移这一轮照常全量跑。
	enrichRestorePath = filepath.Join(filepath.Dir(*cfgPath), clientName+"-enrich-restore.json")
	startupStep("adoptEnrichRestore", func() {
		if adoptEnrichRestore(enrichRestorePath) {
			invalidateMigrationState("enrich restore adopted")
		}
	})
	// 存量 key 归一化,必须夹在这里:要在 importLyricsFromFiles() 之前(否则老文件会按
	// 旧头部标签把刚合并掉的条目又导回来,而且两份文件抢同一个 key,内容每次重启随机翻转),
	// 又要在 lyricsDir() 定下来之后(它得删掉落选条目的导出文件)。见 enrichkey.go。
	startupStep("migrateEnrichKeys", migrateEnrichKeys)
	// 已经存成设备封面的播放器占位图清掉(见 knownplaceholder.go)。位置只有两条约束:loadEnrichCache 之后
	// (要有 enrichPath 才落得了盘)、migrateEnrichKeys 之后(它落盘的得是归一化过的 key)。
	startupStep("migrateKnownPlaceholderCovers", migrateKnownPlaceholderCovers)
	// 占位专辑名下记成封面的播放器图换掉(见 placeholderalbum.go),约束同上。
	startupStep("migratePlaceholderAlbumCovers", migratePlaceholderAlbumCovers)
	// 合唱串存下的 canonical_artist 清掉(见 multicreditcanonical.go),约束同上面几条。
	startupStep("migrateMultiCreditCanonicalArtists", migrateMultiCreditCanonicalArtists)
	// 用户手改 lyrics/ 里的文件同样是外来数据入口,但只进了改过的那几条:跑过的迁移这一轮只补扫它们,
	// 不为一个文件把全库重扫一遍(见 recheckMigrationsFor)。正文小文件缺了、拿没动过的导出文件补回的不补扫。
	startupStep("importLyricsFromFiles", func() {
		if keys := importLyricsFromFilesForRecheck(); len(keys) > 0 {
			recheckMigrationsFor(keys, fmt.Sprintf("%d entries rewritten by lyrics/ files", len(keys)))
		}
	})
	// 下架歌词源留下的内容清掉、交给重新匹配(retiredsource.go)。紧跟 import:lyrics/ 里带着下架源头部的文件刚被导入,
	// 这里连同文件一起清;排在 export 之前。
	startupStep("purgeRetiredLyricSources", purgeRetiredLyricSources)
	// 冠军是独家机器转写的条目清掉、重新自动匹配,同样要在导出之前删它导出过的文件。
	startupStep("resetMachineGeneratedLyrics", resetMachineGeneratedLyrics)
	// 冠军是酷我、没有别家互证的条目整类重选(酷我的机器转写原来认不出),同样在导出之前。
	startupStep("resetUncorroboratedKuwoLyrics", resetUncorroboratedKuwoLyrics)
	// 冠军是酷我、酷我那条曲长超出现在挑选闸的条目重选,同样在导出之前。
	startupStep("resetKuwoDurationMismatchLyrics", resetKuwoDurationMismatchLyrics)
	// 现在这份歌词只有署名的条目清掉、重新自动匹配(判只剩署名的排版多认了几种),同样在导出之前。
	startupStep("resetCreditOnlyLyrics", resetCreditOnlyLyrics)
	// 低可信、另一段录音的冠军改成纯文本兜底,删它导出过的文件,同样在导出之前。
	startupStep("demoteLowConfidenceLyrics", demoteLowConfidenceLyrics)
	// 冠军是 Deezer / Apple Music、那条曲长超出现在名字检索挑选闸的条目重选,同样在导出之前。
	startupStep("resetNameSearchDurationMismatchLyrics", resetNameSearchDurationMismatchLyrics)
	// 冠军是酷狗 / 汽水、那条曲长超出现在搜索挑选闸的条目重选,同样在导出之前。
	startupStep("resetKugouSodaDurationMismatchLyrics", resetKugouSodaDurationMismatchLyrics)
	// 自动收下的纯文本其实没有歌词(只有歌名、占位、署名)的清掉,排在 demoteLowConfidenceLyrics 之后(它会写纯文本)。
	startupStep("clearPlainTextWithoutLyrics", clearPlainTextWithoutLyrics)
	// 冠军的身份现在过不了歌名 / 歌手闸的条目重选,同样在导出之前。
	startupStep("resetContradictedIdentityLyrics", resetContradictedIdentityLyrics)
	// LRCLIB 条目里跟正文不是同一份词的逐字(见 lrclibforeignwords.go)。夹在 import 与 export 之间:清掉的逐字、罗马音由
	// export 同步成删掉对应的文件;排在下面几道修逐字的存量修复之前。
	startupStep("migrateLRCLIBForeignWordTiming", migrateLRCLIBForeignWordTiming)
	// 纯音乐依据只有一家(LRCLIB 或酷狗)的存量条目补记来源,好让补空隔几天再查(见 instrumentalrecheck.go)。只加记号、不改纯音乐标记。
	startupStep("migrateInstrumentalRecheck", migrateInstrumentalRecheck)
	// 存量歌词正文里的 HTML / XML 字符实体(酷狗 `they&apos;re`,见 lyricentities.go)。
	// 紧跟 import:lyrics/ 文件夹赢完之后改的才是权威内容;后面 export 把干净正文写回文件。
	// 也要排在 migrateManualPickMarks 之前(那一步按最终正文算指纹)。
	startupStep("migrateLyricEntities", migrateLyricEntities)
	// 存量歌词的换行统一成 LF、去掉开头的 BOM(见 lyriclineendings.go),同样夹在 import 与 export 之间、
	// 排在 migrateManualPickMarks 之前。
	startupStep("migrateLyricLineEndings", migrateLyricLineEndings)
	// 纯文本被上面两道格式清洗清成空、来源名还留着的条目清掉来源名,删掉只剩占位的正文小文件(danglingplainsource.go)。
	startupStep("clearDanglingPlainLyricsSources", clearDanglingPlainLyricsSources)
	// 存量酷我正文里还留着的烘入译文行(见 bakedtranslation.go),同样夹在 import 与 export 之间、
	// 排在 migrateManualPickMarks 之前(它改正文)。
	startupStep("migrateKuwoSharedStampTranslation", migrateKuwoSharedStampTranslation)
	// 存量译文里腾讯系塞的版权 / 译者声明行(见 translationnotice.go),同样夹在 import 与 export 之间。
	startupStep("migrateTranslationNotices", migrateTranslationNotices)
	// 存量机翻里外文原样没动的行(见 untranslatedmachine.go),同样夹在 import 与 export 之间。
	startupStep("migrateUntranslatedMachineLines", migrateUntranslatedMachineLines)
	// 存量机翻里原文那一行现在不用翻的行(见 untranslatedmachine.go dropUnneededLines),位置同上。
	startupStep("migrateUnneededMachineLines", migrateUnneededMachineLines)
	// 夹在 import 和 export 之间:见 shelveStaleTranslations 的注释——前者让
	// lyrics/ 文件夹赢,后者负责把这里收起 / 放回的译文同步成删掉或重写对应的 .tr.lrc。
	startupStep("shelveStaleTranslations", func() { shelveStaleTranslations() })
	// 逐字歌词的空白词条清洗(存量,见 yrcwhitespace.go)。
	// 必须夹在 import(权威内容已从 lyrics/ 文件夹导回缓存)与 export(把修好的内容写回
	// 导出文件)之间,顺序错了修的就是马上要被覆盖的那一份。
	// 必须排在空白词条归并**之前**:残缺的两数字词条(qrcToYRC 旧实现漏转的)会把相邻的
	// 空白词条"粘住",归并器切不出来;先把词条修成标准三数字形态,下一步才轮得到它们。
	startupStep("migrateQRCLeftoverTokens", migrateQRCLeftoverTokens)
	// 酷狗逐字里漏转的负偏移标记(见 krcnegativeoffsets.go),同样排在空白词条归并之前。
	startupStep("migrateKRCNegativeOffsets", migrateKRCNegativeOffsets)
	// 酷狗逐字里留着的 `[language:]` 行(krclanguageline.go)。在 import 与 export 之间:摘掉之后由 export 重写 .yrc,补上的译文 / 罗马音同理。
	startupStep("migrateKRCLanguageLines", migrateKRCLanguageLines)
	startupStep("migrateYRCWhitespaceTokens", migrateYRCWhitespaceTokens)
	// 整份双空格隔词的压成单空格(见 widewordgap.go)。夹在 import 与 export 之间;排在空白词条归并之后、
	// 重音字母那步之前。
	startupStep("migrateWideWordGaps", migrateWideWordGaps)
	// 重音字母旁多切的空格(见 accentsplit.go)。同样夹在 import 与 export 之间、排在 migrateManualPickMarks 之前;
	// 必须排在空白词条归并之后。
	startupStep("migrateAccentSplits", migrateAccentSplits)
	// 括号里的背景人声拆成背景人声轨(见 bgparen.go)。夹在 import 与 export 之间,导出的文件跟着拆过的正文写;
	// 排在时间轴重挂之前,跟候选那边的先后一致。
	startupStep("migrateParenBackground", migrateParenBackground)
	// 行级时间轴与逐字轴打架时以逐字轴为准重挂(见 lyricstimeline.go)。
	// 同样夹在 import 与 export 之间,理由同上;放在空白词条清洗**之后**,因为那一步会
	// 改动 YRC 的词条结构,重挂要读的是清洗完的最终逐字轴。
	startupStep("migrateLyricTimelines", migrateLyricTimelines)
	// 存量台语歌补记 SongLanguage、清掉普通话拼音(见 hokkien.go)。夹在 import 与 export 之间:清掉的罗马音由
	// exportLyricsFiles 同步成删掉 .roma.lrc;排在 migrateManualPickMarks 之前,那一步按最终内容算指纹。
	startupStep("migrateHokkienSongLanguage", migrateHokkienSongLanguage)
	// 存量里歌词是粤语口语的歌补记粤语、普通话拼音换成粤拼(见 cantoneselyrics.go)。位置跟上一步同一个理由。
	startupStep("migrateCantoneseSongLanguage", migrateCantoneseSongLanguage)
	// 存量粤语歌没标声调的罗马音换成带声调的粤拼(见 jyutping.go)。位置跟上一步同一个理由:换掉的罗马音由
	// exportLyricsFiles 同步成新的 .roma.lrc,排在 migrateManualPickMarks 之前。
	startupStep("migrateTonelessCantoneseRoma", migrateTonelessCantoneseRoma)
	// 存量里引擎生成的粤拼带着对唱署名的重新生成(见 jyutping.go)。位置跟上一步同一个理由。
	startupStep("migrateJyutpingSpeakerLabels", migrateJyutpingSpeakerLabels)
	// 存量里说的已经不是现用歌词的「现用歌词出处」(见 lyricsimport.go migrateStaleAppliedDecisions)。排在 import 之后:
	// 导入改写过的条目由它当场清,这一步只管存量。
	startupStep("migrateStaleAppliedDecisions", migrateStaleAppliedDecisions)
	// 存量网易云封面换原图档(见 netease.go migrateNeteaseCoverURLs)。排在 refreshEnrichIndex 之前,
	// App 读的精简索引里也带封面地址。
	startupStep("migrateNeteaseCoverURLs", migrateNeteaseCoverURLs)
	// 存量条目按播放器给的 id、播放器记的封面补记放过的播放器(见 enrich.go migratePlayersFromRecords)。排在 migrateEnrichKeys 之后
	// (合并过的条目一起补)、refreshEnrichIndex 之前。
	startupStep("migratePlayersFromRecords", migratePlayersFromRecords)
	// 存量条目按 Apple 目录锚点补记 Apple Music 放过(见 enrich.go migratePlayersFromAppleAnchors),锚点缓存上面已经读好。
	startupStep("migratePlayersFromAppleAnchors", migratePlayersFromAppleAnchors)
	// 存量网易云链接跟网易云播放器报的那一首对不上的换成后者(见 neteaselinkcheck.go migrateNeteaseLinksFromPlayer),排在
	// refreshEnrichIndex 之前。
	startupStep("migrateNeteaseLinksFromPlayer", migrateNeteaseLinksFromPlayer)
	// 存量没有时长的条目从收听记录补(见 enrich.go migrateListenDurations),同样排在 refreshEnrichIndex 之前。
	startupStep("migrateListenDurations", func() {
		migrateListenDurations(func() []listenLogLine {
			return readListenLogAt(filepath.Join(filepath.Dir(*cfgPath), clientName+"-listens.jsonl"))
		})
	})
	// 存量条目上按别的时长核过的 ISRC 降级(见 isrcdurationrecheck.go)。排在 migrateEnrichKeys 之后(并过的条目一起看)、
	// migrateListenDurations 之后(它补上的时长要用)、removeOldMigrationBackups 之前(要读合并备份)。
	startupStep("migrateISRCDurationRecheck", func() { migrateISRCDurationRecheck(readEnrichKeyMergeBackups) })
	// 存量「用户选定的源」→「手动选定」留痕(见 manualpickmigrate.go)。
	// 必须排在上面三步**之后**:import / YRC 空白清洗 / 时间轴重挂都会重写 Lyrics 和
	// LyricsYRC,而这一步要按最终内容算指纹。排在它们之前的话指纹当场过期,老用户打开
	// 「手动选定歌词后锁定」照样一首都锁不上,且没有任何迹象。
	startupStep("migrateManualPickMarks", migrateManualPickMarks)
	// 正文只有纯音乐占位的存量条目标上纯音乐(见 instrumentalplaceholder.go)。只打标、不改正文;排在
	// migrateManualPickMarks 之后,它补记的手动选定留痕这一步要看。
	startupStep("migrateInstrumentalPlaceholders", migrateInstrumentalPlaceholders)
	// 按组重搜的那条写法,最近一次评估改成共享那一轮(见 songsharelatest.go)。只动解析决策两槽;排在决策明细挪去旁路目录之前。
	startupStep("migrateShareLatestDecisions", migrateShareLatestDecisions)
	// 导出要把整库列一遍,前面几十步迁移读过的正文这时都没用了:先还掉,别叠在它上面。
	startupStep("releaseSpareMemory", releaseSpareMemory)
	startupStep("exportLyricsFiles", exportLyricsFiles)
	// 判决记录的候选明细挪到旁路目录(decisionstore.go)。
	startupStep("externalizeDecisions", externalizeDecisionsAtStartup)
	startupStep("removeStaleSaveTemps", removeStaleSaveTemps)
	startupStep("removeOldMigrationBackups", removeOldMigrationBackups)
	// 给 App 的精简索引 + 正文小文件(enrichindex.go):缺失或比主缓存旧就重新生成。排在所有会改缓存的
	// 启动迁移之后。
	startupStep("refreshEnrichIndex", refreshEnrichIndexAtStartup)
	// 启动迁移、导入、导出都跑完了:它们读回来、改过的正文,跟小文件逐字节相同的都退回,之后用到再读(bodytext.go)。
	startupStep("enableBodyEviction", enableBodyEviction)
	startupStep("settleEnrichCache", settleEnrichCache)
	startupStep("releaseSpareMemory", releaseSpareMemory)
	// 启动迁移跑完了,从这里起 lyrics_dir 可以热切换;启动期间要是改过它,这一步当场补上。
	enableLyricsDirSwitch()
	// 本地收听日志:刻意**不带** lastfm-/lb- 这类账号域前缀 —— 这份日志存在的全部意义
	// 就是"不依赖任何账号",挂上某个账号的名字就说反了。
	initListenLog(filepath.Join(filepath.Dir(*cfgPath), clientName+"-listens.jsonl"))
	// 「哪些设备封面已确认在中继上」的落盘记录(artworkconfirmed.go)。没有它的话每次
	// 重启都要把 artwork/ 整个 HEAD 一遍 —— 实测一次约 700 次 KV 读。
	artworkConfirmPath = cacheFilePath(clientName + "-artwork-confirmed.json")
	forwardedPath = filepath.Join(filepath.Dir(*cfgPath), clientName+"-lastfm-forwarded.json")
	lfmMirroredPath = filepath.Join(filepath.Dir(*cfgPath), clientName+"-lastfm-mirrored.json")
	lfmSentNPPath = filepath.Join(filepath.Dir(*cfgPath), clientName+"-lastfm-sent-nowplaying.json")
	// 退出时正在放的那一首的收听计时,重启后接着算(sessionresume.go)。
	sessionResumePath = filepath.Join(filepath.Dir(*cfgPath), clientName+"-session-resume.json")
	// ListenBrainz 待重发队列(lbretry.go):会话结束后才失败的收听存在这里,后台重发。
	lbRetryPath = filepath.Join(filepath.Dir(*cfgPath), clientName+"-lb-retry.json")
	// 测试期开关(scrobblehold.go):App 的调试深链写,开着时测试播放不记收听。
	scrobbleHoldPath = filepath.Join(filepath.Dir(*cfgPath), clientName+"-scrobble-hold.json")
	// 停在播放器里的测试曲(scrobblehold.go 的 parkedTestTracks):开关收掉、重启之后照旧挡,换歌才放掉。
	scrobbleHoldParkedPath = filepath.Join(filepath.Dir(*cfgPath), clientName+"-scrobble-hold-parked.json")
	scrobbleHoldUnparkPath = filepath.Join(filepath.Dir(*cfgPath), clientName+"-scrobble-hold-unpark-request.json")
	// 推送暂停(pushhold.go):App 的调试深链写,开着时听歌报告不推。
	pushHoldPath = filepath.Join(filepath.Dir(*cfgPath), clientName+"-push-hold.json")
	lfmRetryPath = filepath.Join(filepath.Dir(*cfgPath), clientName+"-lastfm-retry.json")
	// 已收下的收听(lastfmscrobbled.go),设置页「最近记录」在只读请求用不了时列它。补交子命令写同一个文件。
	lastfmScrobbledPath = filepath.Join(filepath.Dir(*cfgPath), clientName+"-lastfm-scrobbled.json")
	// 收听同步的防回流台账(listensync.go):sync-listens 子命令写,桥接转发前读,同步搬过去的不再转。
	listenSyncLedgerPath = filepath.Join(filepath.Dir(*cfgPath), clientName+"-listen-sync.json")
	lastfmStatusPath = filepath.Join(filepath.Dir(*cfgPath), clientName+"-lastfm-status.json")
	clearLegacyLastfmReadStatus()
	// 各把 Last.fm key 最近的结论(自己的 / 内置的),App 读它挑 key、显示内置 key 的状态(lastfmkeystate.go)。
	lastfmKeysPath = filepath.Join(filepath.Dir(*cfgPath), clientName+"-lastfm-keys.json")
	// 「智能」档的编目判定缓存(见 lastfmcatalog.go)。必须在 lastfmScrobblerIfEnabled
	// 之前设好 —— 匹配器构造时就读它。backfillcli.go 用同一个文件名,两条路径共读一份。
	lastfmCatalogPath = filepath.Join(filepath.Dir(*cfgPath), clientName+"-lastfm-catalog.json")
	// ListenBrainz 智能 / 自定义档按 Last.fm 编目结论改过的写法,App 读它算「第 N 次」(lbrewrites.go)。补交、互相同步子命令写同一个文件。
	lbRewritesPath = filepath.Join(filepath.Dir(*cfgPath), clientName+lbRewritesFileName)
	// 编目判定里现在的判据不会再判出的 match 删掉、下次放到时重判(lastfmcatalogmigrate.go)。要在匹配器读这份缓存
	// (run 里建 Last.fm 客户端)之前。
	migrateLastfmCatalogStaleMatches()
	// 引擎→App 的 Last.fm「最近记录」feed(见 lastfmfeed.go):桥接每次拉到的
	// recenttracks 落盘,App 读它代替自己直连轮询。
	lastfmFeedPath = filepath.Join(filepath.Dir(*cfgPath), clientName+"-lastfm-recent-feed.json")
	// 回填子命令→常驻进程的"feed 提前拉一次"信号文件(见 lastfmfeed.go lastfmFeedNudgePath)。
	lastfmFeedNudgePath = filepath.Join(filepath.Dir(*cfgPath), clientName+"-lastfm-feed-nudge")
	// 引擎→App 的状态通道(眼下只报"网络不通",见 enginestatus.go)。设置这个
	// 路径的同时会清掉上次运行留下的文件 —— 那份状态跟这次进程无关。
	setEngineStatusPath(filepath.Join(filepath.Dir(*cfgPath), clientName+"-collector-status.json"))
	// 引擎→App 的网页推送健康度(见 relaystatus.go),同样一登记就清掉上次运行留下的那份。
	setRelayStatusPath(filepath.Join(filepath.Dir(*cfgPath), clientName+"-relay-status.json"))
	setLBStatusPath(filepath.Join(filepath.Dir(*cfgPath), clientName+"-lb-status.json"))
	setUserKeyStatusPath(filepath.Join(filepath.Dir(*cfgPath), clientName+"-translate-status.json"))
	// ListenBrainz 回执(lbreceipts.go):本机正在播放的 msid、最近一次交成功的收听,App 喜欢和提前拉统计用。
	setLBReceiptsPath(filepath.Join(filepath.Dir(*cfgPath), clientName+"-lb-receipts.json"))
	lbUnsentPath = filepath.Join(filepath.Dir(*cfgPath), clientName+"-lb-unsent.jsonl")
	setParserDriftPath(filepath.Join(filepath.Dir(*cfgPath), clientName+"-parser-drift.json"))
	setQueueMissPath(filepath.Join(filepath.Dir(*cfgPath), clientName+"-queue-reads.json"))
	// App 侧"停止搜索"按钮的信号文件路径(见 enrichcancel.go)——跟 Swift 那边
	// LyricsManagerView.cancelPlaceholderSearch 写入的路径逐字节一致。
	setEnrichCancelRequestPath(filepath.Join(filepath.Dir(*cfgPath), clientName+"-enrich-cancel-request.txt"))
	// App 侧改歌词缓存的请求目录(见 enrichedit.go)——跟 Swift 那边 EnrichEditChannel 的目录名逐字节一致。
	setEnrichEditDir(filepath.Join(filepath.Dir(*cfgPath), clientName+"-enrich-requests"))
	// 「歌词管理」的「重试无歌词条目」请求文件 + 进度状态文件(见 lyricsfillsweep.go)。
	setLyricsFillPaths()
	// 「歌词管理」的「重新自动匹配」请求文件 + 状态文件(见 lyricsrematch.go)。
	setLyricsRematchPaths()
	// 「播客」单集文字稿的请求文件 + 回复文件(见 applepodcaststranscript.go)。
	setPodcastTranscriptPaths()
	// App 显示自定义歌词来源交的封面时请引擎代取的请求目录和封面目录(见 plugincoverapp.go)。
	setPluginCoverDirs()
	// 换逐字格式的进度状态文件(见 lyricswordformatstatus.go)。
	setLyricsWordFormatStatusPath()
	// 导入清单 + 进度(见 prefetchimport.go)。
	setPrefetchImportPaths()
	// 推送记录、推送页「测一下」的请求和结果(见 notifytest.go)。
	setNotifyPaths()
	setDigestExtrasPaths()
	weeklyDigestPath = filepath.Join(filepath.Dir(*cfgPath), clientName+"-lastfm-weekly.json")
	dailyDigestPath = filepath.Join(filepath.Dir(*cfgPath), clientName+"-lb-daily.json")
	monthlyDigestPath = filepath.Join(filepath.Dir(*cfgPath), clientName+"-monthly-digest.json")
	yearlyDigestPath = filepath.Join(filepath.Dir(*cfgPath), clientName+"-yearly-digest.json")
	topArtistsStatePath = filepath.Join(filepath.Dir(*cfgPath), clientName+"-lastfm-top-artists.json")

	lb := &lbClient{root: cfg.APIRoot, token: cfg.Token, user: cfg.User, hc: lbHTTPClient(), dryRun: *dryRun, alerter: alerterFromConfig(cfg)}
	// 从这里起 config.json 改了就热重读,不用重启(configreload.go)。放在上面那些按 cfg 设好的
	// 状态之后:热重读换快照时要拿它们当"旧值"比。
	setLiveConfigAt(*cfgPath, cfg, cfgBaseline)
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	// 第一个信号只用来开始收尾(run 里的最后一次提交 + 整份缓存保存,最长十几秒)。收到之后马上恢复
	// 默认处置:收尾卡住时再按一次 Ctrl-C / 再发一次 SIGTERM 就直接退出,而不是被 NotifyContext 一直吞掉。
	go func() {
		<-ctx.Done()
		stop()
	}()

	log.Printf("%s %s starting (dry-run: %v)", clientName, clientVersion, *dryRun)
	// 紧跟在版本行后面:排查任何行为差异之前,先把"配置不一样"这个变量排除掉。
	logFeatureSnapshot()
	// 歌词源插件(设置里一个都没开时这一层什么都不做):开着的先登记成歌词来源,之后跟着设置和插件目录走,
	// 见 pluginloader.go。
	stopLyricPlugins := startLyricPlugins(ctx)
	// 存量设备封面补传。放后台:它只是把已有的图确认/补到中继上,不该挡住 run()。
	// 先读回上次的确认记录 —— 记录里还没过期的那些这一轮直接跳过,不重复 HEAD
	// (见 artworkconfirmed.go 头注:这是把「每次重启约 700 次 KV 读」降到 0 的那一步)。
	// 必须在 sweepDeviceArtwork 之前,也必须在 artworkRelayURL 定下来之后(换中继要作废旧记录)。
	loadArtworkConfirmed()
	startArtworkSweep(ctx)
	// 设备封面目录里没人引用、一阵子没用过的图删掉,指向本机没有的设备封面的字段清掉(deviceartworkprune.go),一天一次。
	startDeviceArtworkPrune(ctx)
	// 存量 Apple 链接(目录锚点给的除外)按现在挑链接的规则重核一遍(applelinkrecheck.go),要联网,同样放后台。
	startAppleLinkRecheck(ctx)
	// 存量里从本机曲库记下、现在不认的曲目 id 清掉(locallibrarylinks.go),要读别的 App 的本机数据,同样放后台。
	startLocalLibraryLinkRecheck(ctx)
	// 存量里从同名另一条写法借来的 Amazon ISRC 拿掉(amazonborrowedisrc.go),要读 Amazon 的本机目录缓存,同样放后台。
	startAmazonBorrowedISRCCleanup(ctx)
	// 存量里同名另一版那张专辑的 Amazon 播放器封面拿掉(amazonforeigncover.go),要读 Amazon 的本机目录缓存,同样放后台。
	startAmazonForeignPlayerCoverCleanup(ctx)
	// 存量 Apple 链接换成已校验目录锚点的页面(applecataloglink.go),要联网,同样放后台。
	startAppleCatalogLinkMigration(ctx)
	startArtistAliasRecheck(ctx)
	// 存量 Apple 歌曲页按合作署名重核(applecreditlinks.go),要联网,同样放后台。
	startAppleCreditLinkRecheck(ctx)
	// 存量里早先预生成的韩文罗马音换成按读音的(koreanroma.go),要起 helper 子进程,同样放后台。
	startLegacyKoreanRomaMigration(ctx)
	// 存量里按旧算法预生成的读音按现在的算法重算(staleroma.go),同样起 helper、放后台。
	startStaleGeneratedRomaMigration(ctx)
	// 存量里日 / 韩 / 中以外几种文字的歌补预生成读音(worldroma.go),同样起 helper、放后台。
	startWorldRomaBackfill(ctx)
	// 该有预生成读音却空着的条目定期补算(missingroma.go),同样起 helper、放后台。
	startMissingRomaBackfill(ctx)
	startExportRomaRefresh(ctx)
	// 常驻进程里播放热路径的保存走 2 秒节流(见 enrichsave.go);退出前把排着的那次补写当场做掉。
	enableEnrichSaveThrottle()
	err = run(ctx, cfg, lb)
	// 自己拉起的 plugin-host 进程在退出前收掉。
	stopLyricPlugins()
	flushEnrichSave()
	// 增量重算攒着的实体表(songentitystore.go)。后台循环收到取消也会写,但 main 不等它,在这里同步再写一次;
	// 放在缓存落盘之后(18 章决策 8 的顺序)。
	flushSongEntityTable()
	if err != nil && ctx.Err() == nil {
		fatalExit(exitReasonRunError, "err=%v", err)
	}
	// 走到这里是正常收尾。ctx 被信号取消(launchctl kickstart -k 重启、bootout 卸载、终端 Ctrl-C
	// 都是 SIGTERM / SIGINT)是常驻引擎最常见的退出,这条路要打一行日志,不然排「引擎为什么
	// 自己退了」只能拿 launchd 状态猜。见 exitreason.go。
	if ctx.Err() != nil {
		logExit(exitReasonSignal, "context canceled by SIGTERM/SIGINT")
	} else {
		logExit(exitReasonRunReturned, "run returned without error")
	}
}
