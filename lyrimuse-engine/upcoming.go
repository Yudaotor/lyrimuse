package main

import (
	"context"
	"log"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

// 预取「接下来会播的那几首」,而不是「同一张专辑里的其它曲目」。
//
// ## 为什么是两层,不是替换
//
// 队列是**播放器自己的私有状态**,只能一家一家去它的本地文件里读;而同专辑那条路
// (albumprefetch.go)按**歌词来源**分流 —— 拿网易云的专辑接口答"这张专辑有哪些歌",
// 对所有播放器通用。实测下来有两家拿不全队列:
//
//   Spotify      —— AppleScript 字典里只有单个 current track;但本机有客户端的播放状态文件和
//                   缓存,拼起来就是列表的曲目表(旧版客户端见 spotifyqueue.go,新版见 spotifylistplayer.go)。
//                   新版开着随机、自动续播时放弃 —— 顺序不落盘。
//   Apple Music  —— 播本地资料库内容时能读(见 appleMusicUpcoming),但播 Apple Music
//                   目录的歌单/电台时 current playlist 直接报 -1728,而且那个歌单根本
//                   不在 playlists 列表里 —— 脚本接口看不见云端内容。
//   YouTube Music(网页)—— 读页面上的播放队列(见 ytmusicqueue.go),名字按账号语言本地化的那部分
//                   歌对不上播放器报的名字。
//   Spotify 网页版 —— 读网页播放器自己的队列接口(见 spotifyweb.go),名字跟 MediaSession 同源。
//   KKBOX        —— 打乱后的队列不落盘;落盘的是播放上下文和那个歌单 / 专辑的接口缓存,拼出整份曲目表
//                   (见 kkboxqueue.go)。开着随机时按 shuffleCandidates 交一批。
//   Kaset        —— App 代问它的 AppleScript `get play queue`,队列就是播放顺序(开随机也是);曲目身份由 App
//                   整理好(见 kasetqueue.go)。
//   洛雪音乐     —— 本地库里有各列表的曲目和顺序,记着在放哪个列表的第几首(见 lxmusic.go);「稍后播放」不落盘。
//                   开着随机时按 shuffleCandidates 交一批。
//   VOX          —— 读它沙盒容器里的播放列表库(见 voxqueue.go)。
//   Pine Player  —— App 经辅助功能读它界面上的播放列表(见 pinequeue.go);随机开没开读不出,从换歌行为推断。
//   reAMP        —— App 读它退出时存的 playlist.m3u(见 reampqueue.go),当前这首不在里面就退回。
//   Serato DJ    —— 没有队列,读历史库里 DJ 挑出来待放的 Prepare 面板(见 seratoqueue.go),面板空就退回。
//   Spotube      —— 读它存在本机的队列文件(见 spotubequeue.go),存的就是播放顺序;循环档不落盘。
//   any-listen   —— 读它库里的播放队列和播放顺序设置(见 anylistenqueue.go),当前这首不在队列里就退回。
//
// 所以队列路径拿不到时**退回同专辑预取**,而不是什么都不做:这些情况恰恰会从"有预取"
// 退成"没有"。系统层面也没有兜底 —— MediaRemote 的导出符号里,队列相关的全是
// PlaybackQueueDataSource*(App 发布自己的队列)和 InsertSystemAppPlaybackQueue*(往
// 系统 App 队列里塞),GetNowPlaying* 系列只有 Info/Artwork/Client/Player/PlaybackState,
// 没有任何"读当前播放队列"的接口。别再去找那个通用方案了,它不存在。

// prefetchUpcomingCount 是往前看几首。
//
// 取 5 而不是"整条队列":队列动辄几十上百首(实测网易云 552、酷狗 100),而这条路径本身
// 就是"自己把自己打限流"最大的放大器(见 albumprefetch.go 的 waitPrefetchResolved)。5 首足够覆盖"等真播到
// 那首时已经解析好"这个目的 —— 按每首 3~4 分钟算,5 首是往前看二十分钟。
const prefetchUpcomingCount = 5

// upcomingTrack 是队列里接下来会播的一首。
//
// 跟 albumTrack 分开而不是复用:那个结构假设整批曲目**同属一张专辑**(album 由调用方
// 统一传进来),而队列里每首歌的专辑各不相同,少这一个字段就会把整条队列的专辑名写成
// 当前这首的。
type upcomingTrack struct {
	artist, title, album string
	// duration 是秒;0 表示这个来源没给,交给解析路径自己去问。
	duration float64
	// videoID:YouTube Music 的 videoId(Kaset 的队列给);别家为空。解析时挂到 ctx 上,换名重搜能问到原名(ytmusiccredit.go)。
	videoID string
	// path:放本机文件、队列带着文件路径的播放器待播的那个文件;别家为空。解析时挂到 ctx 上,网易云那条源按文件
	// 标签里的曲目 id 取(neteasefilekey.go),readsUpcomingLocalFileLyrics 名单里的播放器读文件旁的歌词。
	path string
}

// upcomingFromQueue 取这个播放器接下来会播的几首。
//
// ok=false 有两种含义,调用方不需要区分(都退回同专辑预取):这家播放器拿不到队列,或者
// 这一刻拿不准 —— 后者是常态,不是异常:队列文件可能停在上一次播放、当前这首可能根本
// 不在队列里(用户刚手点了另一首)、Apple Music 可能开着随机播放。**宁可退回也不硬撑**,
// 猜错的代价是预取一批不会播的歌,白占那条本就稀缺的解析带宽。
func upcomingFromQueue(artist, title, album, bundleID string, durationSecs float64, n int) ([]upcomingTrack, bool) {
	if queueStreamHasCachedFile(bundleID, durationSecs) {
		return nil, false
	}
	switch bundleID {
	case sodaMusicBundleID:
		// 推荐流与听歌模式的队列落在 QueueCache;歌单、专辑这类点播的队列不落盘,改看客户端预载了哪几首。
		if res, ok := sodaUpcoming(artist, title, n); ok {
			return res, true
		}
		return sodaUpcomingFromPreload(artist, title, n, time.Now())
	case qqMusicBundleID:
		return qqUpcoming(artist, title, n)
	case kugouMusicBundleID:
		return kugouUpcoming(artist, title, n)
	case neteaseMusicBundleID:
		return neteaseUpcomingAnyQueue(artist, title, n)
	case appleMusicBundleID:
		return appleMusicUpcoming(artist, title, n)
	case spotifyBundleID:
		return spotifyUpcoming(artist, title, n)
	case kkboxBundleID:
		return kkboxUpcoming(artist, title, n)
	case amazonMusicBundleID:
		return amazonUpcoming(artist, title, n)
	case kasetBundleID:
		return kasetUpcoming(artist, title, n)
	case reampBundleID:
		// 列表在它退出时存的 playlist.m3u 里,App 代读(reampqueue.go)。
		return reampUpcoming(artist, title, n)
	case voxBundleID:
		// 脚本接口不给播放列表,读它沙盒容器里的库(voxqueue.go)。
		return voxUpcoming(artist, title, n)
	case pinePlayerBundleID:
		// 没有脚本接口、列表不落盘,App 经辅助功能读它界面上的播放列表(pinequeue.go)。
		return pineUpcoming(artist, title, n)
	case plexampBundleID:
		// 队列在 Plex 服务器上,读它要账号令牌,退回同专辑预取。
		return nil, false
	case swinsianBundleID:
		// App 代问它的播放队列(swinsianqueue.go)。
		return swinsianUpcoming(artist, title, n)
	case audirvanaBundleID:
		// 脚本字典里没有播放队列,退回同专辑预取(02 章决策 254)。
		return nil, false
	case seratoDJBundleID:
		// 没有播放队列,读 DJ 拖进 Prepare 面板的候选(seratoqueue.go);面板空时退回同专辑预取。
		return seratoUpcoming(artist, title, n)
	case foobar2000BundleID:
		// 列表落盘在它的配置目录里,App 代读(foobarqueue.go)。
		return foobarUpcoming(artist, title, n)
	case pearDesktopBundleID:
		// 开着它的本机接口时 App 代读队列,整理成跟 Kaset 同一种回包(kasetqueue.go);没开时退回同专辑预取。
		return pearUpcoming(artist, title, n)
	case lxMusicBundleID:
		return lxMusicUpcoming(artist, title, n)
	case kuwoMusicBundleID:
		// 「播放列表」面板那一份在它容器的库里(kuwoqueue.go);电台的歌不在里面,认不出就退回同专辑预取。
		return kuwoUpcoming(artist, title, n)
	case bodianMusicBundleID:
		// 列表不落盘,读它的运行日志(bodianqueue.go):「推荐」有整份,别的列表只有它预取的下一首。
		return bodianUpcoming(artist, title, n)
	case myGoMusicBundleID:
		// 没有对外队列接口,读它的会话快照(mygoqueue.go;最多晚 30 秒,当前这首对不上就退回)。
		return myGoUpcoming(artist, title, n)
	case cogBundleID:
		// 脚本接口只给当前那一条,读它沙盒容器里的库(cogqueue.go)。
		return cogUpcoming(artist, title, n)
	case iinaBundleID:
		// 播放列表只在它内存里,App 读它菜单栏里的那一份(iinaqueue.go)。
		return iinaUpcoming(artist, title, n)
	case streetVoiceCNBundleID:
		// 街声只读取系统正在播放的信息，不读客户端队列。有专辑时沿用同专辑预取。
		return nil, false
	case weReadBundleID:
		// 听书整段按有声内容处理、开播就不预取(playerMarksSpoken);走到这里也没有可预取的歌,不退回同专辑预取。
		return nil, true
	case anyListenBundleID:
		// 读它库里的播放队列(anylistenqueue.go);当前这首不在队列里就退回同专辑预取。
		return anyListenUpcoming(artist, title, n)
	case vlcBundleID:
		// 播放列表只在它内存里,App 经辅助功能读它主窗口那张表(vlcqueue.go);没授权、读不到时退回同专辑预取。
		return vlcUpcoming(artist, title, n)
	case applePodcastsBundleID:
		// 「播客」放的全是播客单集,App 整个当没在放音乐、不写播放状态,走不到这里;真走到也没有可预取的歌,不退回同专辑预取。
		return nil, true
	case ytmRsBundleID:
		// 读它设置文件里的会话快照(ytmrsqueue.go;窗口在后台时可能几小时不更新,当前这首对不上就退回同专辑预取)。
		return ytmRsUpcoming(artist, title, n)
	case spotubeBundleID:
		// 读它存在本机的队列文件(spotubequeue.go);换歌、改队列都当场重写。
		return spotubeUpcoming(artist, title, n)
	}
	return browserUpcoming(artist, title, bundleID, durationSecs, n)
}

// queueStreamHasCachedFile:Cog、foobar2000、reAMP 放网络电台流时传进来的时长不是正数(播放器原始报的;App 补上缓存曲长的,
// 调用方按 App 的 stream 标记换回 0,见 snapshot.upcomingDurationSecs),而 local_file 仍可能是按歌手歌名记下的同名本机文件;队列定位按文件认会认成列表里那个文件那一行,预取它后面的几首。
// 流的后面没有可推的下一首,退回同专辑预取(流没有专辑,等于不预取)。见 02 章决策 278。
func queueStreamHasCachedFile(bundleID string, durationSecs float64) bool {
	switch bundleID {
	case cogBundleID, foobar2000BundleID, reampBundleID:
		return durationSecs <= 0
	}
	return false
}

// browserQueueStatus 是浏览器里一路队列探针的结论。
type browserQueueStatus int

const (
	browserQueueUnavailable browserQueueStatus = iota // 没配对这个平台、没有这个网站的标签页、App 没跑成、后面没有曲目
	browserQueueMismatch                              // 读到了队列,但页面上的当前这首跟播放器报的对不上
	browserQueueOK
)

type browserQueueResult struct {
	tracks []upcomingTrack
	status browserQueueStatus
	seen   string // status 为 browserQueueMismatch 时,页面上的当前这首(给日志用)
}

// browserQueueRetryDelay:页面上的当前这首跟播放器报的对不上时,隔多久重读一次。换歌那一拍网页的队列
// 高亮常常还停在上一首,MediaSession 已经换了。单测设成 0。
var browserQueueRetryDelay = 2 * time.Second

// browserUpcoming 是浏览器里的网页播放器那一支:YouTube Music(页面 DOM,见 ytmusicqueue.go)、Spotify
// 网页版(网页播放器自己的队列接口,见 spotifyweb.go)。两边都要「当前这首」对得上播放器报的才认,同时开着
// 两个标签页也不会读错;没配对这个平台的浏览器直接 ok=false。只要有一路是"对不上",隔
// browserQueueRetryDelay 重读一次;第二次仍对不上才记日志,换歌那一拍的时差不刷屏。
func browserUpcoming(artist, title, bundleID string, durationSecs float64, n int) ([]upcomingTrack, bool) {
	for attempt := 0; ; attempt++ {
		yt := ytmusicUpcoming(artist, title, bundleID, durationSecs, n)
		if yt.status == browserQueueOK {
			return yt.tracks, true
		}
		sp := spotifyWebUpcoming(artist, title, bundleID, n)
		if sp.status == browserQueueOK {
			return sp.tracks, true
		}
		if yt.status != browserQueueMismatch && sp.status != browserQueueMismatch {
			return nil, false
		}
		if attempt > 0 {
			for _, r := range []struct {
				name string
				res  browserQueueResult
			}{{"ytmusic", yt}, {"spotify web", sp}} {
				if r.res.status == browserQueueMismatch {
					log.Printf("%s upcoming: page is on %q, player reports %q; falling back to album prefetch", r.name, r.res.seen, artist+" - "+title)
				}
			}
			return nil, false
		}
		time.Sleep(browserQueueRetryDelay)
	}
}

var (
	upcomingMu sync.Mutex
	// lastUpcomingKey 是上一次真的起过预取的那首歌的 enrich key。
	//
	// 判据是**当前这首歌**,不是像同专辑那条路那样记专辑名:队列是动态的(用户随时
	// 会换歌单、汽水的推荐流每次还会续新的),同一条队列里换了首歌就该重新往前看 5 首。
	lastUpcomingKey string
	// lastUpcomingStamp 是起那一批时这家播放器队列文件的改写标记(upcomingQueueStamp),同一首歌期间
	// 标记变了就重读一次队列(refreshUpcomingOnQueueChange)。
	lastUpcomingStamp string
	// upcomingGen 每真换一首歌加一。一批预取起下一首之前比一次:用户连跳几首时,上一首那批
	// 还没排完的不再往下起 —— 那些歌多半不会播了,却跟新的这批抢同一批歌词源。
	upcomingGen atomic.Uint64
	// upcomingQueueReads:prefetchUpcoming 起的 goroutine 里读队列文件那一段。测试换队列文件路径之前靠它等读完,否则它还在
	// 读路径时测试就把路径换掉了。后面排解析那一段会等上一首解析完,不算在里面。
	upcomingQueueReads sync.WaitGroup
)

// prefetchUpcoming 在真正换到一首新歌时调用,整个函数体在独立 goroutine 里跑。
//
// 队列拿得到就预取"接下来那几首",拿不到退回同专辑预取 —— 两层的理由见文件头注。
func prefetchUpcoming(currentArtist, currentTitle, album, bundleID string, durationSecs float64) {
	key := enrichKey(currentArtist, currentTitle, album)
	upcomingMu.Lock()
	if lastUpcomingKey == key {
		upcomingMu.Unlock()
		return // 同一首歌重复触发(暂停恢复、位置校正),上一轮该起的都起过了
	}
	lastUpcomingKey = key
	lastUpcomingStamp = upcomingQueueStamp(bundleID)
	gen := upcomingGen.Add(1)
	upcomingMu.Unlock()

	// 只有上面那把锁留在同步段。读队列要碰盘(网易云那份 1.3MB JSON、QQ 还要 exec 一次
	// plutil),放在 poller 的 handle() 线程上会把"正在播放"的推送一起拖住。
	upcomingQueueReads.Add(1)
	go func() {
		// 读的是各家播放器私有的二进制 / JSON / plist,格式随对方升级而变。解析里万一有没挡住的
		// 越界,丢掉这一轮预取就够了,不能让它带走整个进程(这里没有别的 recover)。
		defer func() {
			if r := recover(); r != nil {
				log.Printf("upcoming prefetch: reading the %s queue panicked (%v), skipping this track", bundleID, r)
				noteQueueRead(bundleID, currentArtist, currentTitle, album, false)
			}
		}()
		tracks, ok := func() ([]upcomingTrack, bool) {
			defer upcomingQueueReads.Done()
			tracks, ok := upcomingFromQueue(currentArtist, currentTitle, album, bundleID, durationSecs, prefetchUpcomingCount)
			// 读的这会儿又换了歌,对不上当前这首是正常的,不算读不到;电台流没有队列可读,同样不算。
			if ok || (upcomingGen.Load() == gen && !queueStreamHasCachedFile(bundleID, durationSecs)) {
				noteQueueRead(bundleID, currentArtist, currentTitle, album, ok)
			}
			return tracks, ok
		}()
		if !ok {
			prefetchAlbumSiblings(currentArtist, currentTitle, album, bundleID)
			return
		}
		queueUpcomingEnrich(tracks, gen)
	}()
}

// upcomingQueueStamp 是这家播放器队列文件此刻的改写标记;"" = 这家不按文件变化重读。
// 只给「放到一半队列会被改写」的播放器:网易云「下一首播放」把歌插进 playingList 并当场重写这份文件,
// 不重读的话插进来的歌要等它开播才有人去解析。见 09 章决策 224。洛雪是快放完时预加载下一首写了本地库(lxMusicPreloadedNext)。
// foobar2000 换了列表要开播后 4~5 秒才把它写进 .fplite,开播那一刻读到的是上一份(foobarQueueStamp)。
// Serato DJ 的 Prepare 面板多半在这一首放着时才被拖进下一首(seratoPrepareStamp)。any-listen 放到一半往「稍后播放」加歌、改列表(anyListenQueueStamp)。
// 波点开播后才预取下一首、推荐列表放着放着往后加、切单曲循环都只写进日志(bodianQueueStamp)。
// 新版 Spotify 放到一半往队列里加歌(spotifyQueueStamp)。Spotube 改队列、放到最后一首时自动续上推荐(spotubeQueueStamp)。
func upcomingQueueStamp(bundleID string) string {
	switch bundleID {
	case neteaseMusicBundleID:
		return neteaseQueueStamp()
	case lxMusicBundleID:
		return lxMusicQueueStamp()
	case foobar2000BundleID:
		return foobarQueueStamp()
	case myGoMusicBundleID:
		return myGoQueueStamp()
	case cogBundleID:
		return cogQueueStamp()
	case seratoDJBundleID:
		return seratoPrepareStamp()
	case anyListenBundleID:
		return anyListenQueueStamp()
	case bodianMusicBundleID:
		return bodianQueueStamp()
	case spotifyBundleID:
		return spotifyQueueStamp()
	case spotubeBundleID:
		return spotubeQueueStamp()
	}
	return ""
}

// refreshUpcomingOnQueueChange 在同一首歌的每一拍调用:这首起过预取、而队列文件在那之后被改写过,就重起一批。
// 已解析 / 在途的曲目照旧跳过,只有新排进来的那几首会真的去解析。
func refreshUpcomingOnQueueChange(currentArtist, currentTitle, album, bundleID string, durationSecs float64) {
	stamp := upcomingQueueStamp(bundleID)
	if stamp == "" {
		return
	}
	key := enrichKey(currentArtist, currentTitle, album)
	upcomingMu.Lock()
	changed := lastUpcomingKey == key && lastUpcomingStamp != stamp
	if changed {
		lastUpcomingKey = ""
	}
	upcomingMu.Unlock()
	if !changed {
		return
	}
	log.Printf("upcoming prefetch: the %s queue changed mid-track, reading it again", bundleID)
	prefetchUpcoming(currentArtist, currentTitle, album, bundleID, durationSecs)
}

// queueUpcomingEnrich 把这几首丢进后台解析,跟正常路径共用同一套 enrichCache/enrichInflight
// 去重 —— 真播到那首时不会重复解析。一次只跑一首、上一首跑完才起下一首(waitPrefetchResolved),
// 理由同 albumprefetch.go:这条路径一次排一批,几首叠在一起跑会跟"正在播的那首"抢同一批歌词源。
// upcomingNeedsResolve:这首还没解析过、也没在解析中(只读判断,不占位)。判据与 queueUpcomingEnrich 同一套 ——
// 精确键没命中再宽松找一次(理由见那边)。给「列表很大、只挑没解析过的补几首」的来源用(QQ 随机播放)。
func upcomingNeedsResolve(t upcomingTrack) bool {
	if t.title == "" {
		return false
	}
	key := enrichKey(t.artist, t.title, t.album)
	enrichMu.Lock()
	defer enrichMu.Unlock()
	if _, ok := enrichCache[key]; ok {
		return false
	}
	if _, ok := canonicalEnrichKey(key); ok {
		return false
	}
	_, inflight := looseInflightKey(key)
	return !inflight
}

// gen 是起这一批时的 upcomingGen;为 0 表示不跟换歌挂钩(一直排到底)。
func queueUpcomingEnrich(tracks []upcomingTrack, gen uint64) {
	queued := 0
	var prevKey string // 上一首起了解析的预取曲目,起下一首前等它跑完
	for _, t := range tracks {
		if t.title == "" {
			continue
		}
		key := enrichKey(t.artist, t.title, t.album)
		// 先只看、等完上一首再重查并占位,理由同 albumprefetch.go 同一处。
		eligible := func(claim bool) bool {
			enrichMu.Lock()
			cachedKey := key
			_, exists := enrichCache[key]
			if !exists {
				// 宽松再找一次:队列里的曲目名来自**播放器自己的曲库**,跟解析时写进缓存的
				// 拼法在繁简、中英文空格、多歌手分隔符上系统性不一致(同 albumprefetch.go
				// 那两段注释讲的坑)。精确没命中不等于没解析过。
				if alt, found := canonicalEnrichKey(key); found {
					exists, cachedKey = true, alt
				}
			}
			_, inflight := looseInflightKey(key)
			ok := !exists && !inflight
			if ok && claim {
				enrichInflight[key] = true
			} else if exists && !claim {
				// 解析过、但还没译文的(开机翻之前解析的,或上次没翻成):播到之前补上,见 translatestart.go。
				translateUpcomingLocked(cachedKey)
			}
			enrichMu.Unlock()
			return ok
		}
		if !eligible(false) {
			continue
		}
		// 播客单集不是歌,不预取(App 那边也不报它,见 LyrimuseCore 的 KasetVideoKind)。
		if t.videoID != "" && kasetPodcastEpisode(t.videoID) {
			continue
		}
		if prevKey != "" {
			// 只在真要起下一个之前才等 —— 跳过的(已解析/在途)不用等。
			waitPrefetchResolved(prevKey)
		}
		if gen != 0 && upcomingGen.Load() != gen {
			log.Printf("upcoming prefetch: switched to another track, stopping this batch after %d queued", queued)
			return
		}
		if !eligible(true) {
			continue
		}
		queued++
		prevKey = key
		// isNewTrack 传 false:这一刻的设备 Now Playing 数据对应的是**正在播的那首**,
		// 不能拿来当这些曲目的封面(同 albumprefetch.go 的调用点)。
		// 曲名先过 normEnrichTitle,跟 trackEnrichment 发起搜索用同一份查询词:key 里剥掉的尾括号
		// (「（合作音乐人:X）」这类)原样发给歌词源会全部落空,落下的空条目正好占着播放时的 key。
		// 解析完接着排机翻,播到时译文已经在缓存里(见 translatestart.go)。videoId 只有 Kaset 的待播带,
		// 换名重搜时用它问 YouTube Music 登记的原名(见 ytmusiccredit.go);本地文件的路径只有放本地文件的播放器的待播带。
		// 挂上先上屏的目标:这一轮首轮还没收齐时这首开播了,照首次解析的规矩先上屏(见 earlylyrics.go)。
		ctx := withEarlyLyricsTarget(withLocalFilePath(withYouTubeMusicVideoID(context.Background(), t.videoID), t.path), key)
		go resolveEnrichAsync(withBackgroundOutbound(withPlayerQueueTrack(withLyricSearchTitle(withTranslateAfterResolve(ctx), lyricSearchTitle(t.title)))), key, t.artist, normEnrichTitle(t.title), t.album, "", t.duration, false)
	}
	// 正常路径也打一行 —— 同专辑那条路当初只在"超上限被跳过"时打日志,于是"预取到底跑没跑"
	// 完全不可观测,排查时卡在过这一点上。
	log.Printf("upcoming prefetch: %d from queue, %d queued", len(tracks), queued)
}

// queueMatch 是队列里一条跟此刻在播那首的相符程度,数值越大越可信。
type queueMatch int

const (
	queueNoMatch    queueMatch = iota
	queueLooseMatch            // 歌名对上、歌手至少有一位对上
	queueExactMatch            // 「歌手|歌名」整串对上
)

// queueCurrentMatcher 在播放器的本地队列里认出此刻在播的这首(网易云 / QQ 音乐 / 酷狗共用)。
//
// 先按「歌手|歌名」整串比;对不上再按歌名比、歌手至少有一位对得上 —— 多人合作的歌,系统「正在播放」
// 常只报其中一位,整串比永远对不上,整份队列就一首都预取不到(见 09 章决策 220)。歌名一样、
// 歌手一位都对不上的不算:那多半是队列还停在上一次播放。
type queueCurrentMatcher struct {
	want, wantTitle string
	artists         map[string]bool
}

func newQueueCurrentMatcher(artist, title string) queueCurrentMatcher {
	m := queueCurrentMatcher{
		want:      loosenEnrichKey(artist + "|" + title),
		wantTitle: loosenEnrichKey(title),
		artists:   map[string]bool{},
	}
	for _, a := range strings.FieldsFunc(artist, isArtistCreditSep) {
		if k := loosenEnrichKey(strings.TrimSpace(a)); k != "" {
			m.artists[k] = true
		}
	}
	return m
}

// match 判队列里的一条。artist 是这一条的整串署名,几位之间用什么分隔都行。
func (m queueCurrentMatcher) match(artist, title string) queueMatch {
	if loosenEnrichKey(artist+"|"+title) == m.want {
		return queueExactMatch
	}
	if m.wantTitle == "" || loosenEnrichKey(title) != m.wantTitle {
		return queueNoMatch
	}
	for _, a := range strings.FieldsFunc(artist, isArtistCreditSep) {
		if m.artists[loosenEnrichKey(strings.TrimSpace(a))] {
			return queueLooseMatch
		}
	}
	return queueNoMatch
}

// queueCurrentIndex 在 n 条里找此刻在播的这首,找不到返回 -1。hint 是播放器自己记下的当前位置
// (没有就传 -1)。整串对上的优先于只对上一位歌手的,哪怕后者排在前面;同一档里 hint 优先,其次取最靠前的。
func queueCurrentIndex(n, hint int, match func(i int) queueMatch) int {
	best, bestLevel := -1, queueNoMatch
	if hint >= 0 && hint < n {
		if level := match(hint); level == queueExactMatch {
			return hint
		} else if level > queueNoMatch {
			best, bestLevel = hint, level
		}
	}
	for i := 0; i < n; i++ {
		if i == hint {
			continue
		}
		level := match(i)
		if level == queueExactMatch {
			return i
		}
		if level > bestLevel {
			best, bestLevel = i, level
		}
	}
	return best
}
