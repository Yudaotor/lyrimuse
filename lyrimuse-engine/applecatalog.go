package main

import (
	"context"
	"encoding/json"
	"fmt"
	"log"
	"log/slog"
	"math"
	"net/http"
	neturl "net/url"
	"os"
	"reflect"
	"regexp"
	"slices"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
)

// ---- Apple 目录锚点 ----
//
// 系统「正在播放」信息里有一个字段 `uniqueIdentifier`(MediaRemote 的
// kMRMediaRemoteNowPlayingInfoUniqueIdentifier),App 读出来写进播放状态的 `track.catalog_track_id`。
// 放 **Apple Music 目录曲目**(流媒体/加进资料库的目录条目)时,它就是 **Apple 的目录
// 曲目 ID**:拿它去 iTunes lookup,回来那一条的 trackTimeMillis 跟同一份快照的 duration 逐位一致(实测)。
//
// 于是一次 lookup 就能拿到这条曲目的**权威**元数据:曲目署名、**专辑署名**
// (collectionArtistName,只在它与曲目署名不同时才出现——正好是"客串/群星/演唱会嘉宾"
// 这类曲目)、专辑 ID、以及权威时长。
//
// 两个必须守住的边界,都是实测出来的:
//
//  1. **只对 Apple Music 目录曲目成立**。用户自己导入/购买的文件,uniqueIdentifier 是一个
//     任意的 64 位本地持久 ID,可以是负数——实测本地导入的曲目拿到负数,直接拿去 lookup 是
//     HTTP 400,取绝对值是 0 results。所以 trackID<=0 一律不发请求。
//  2. 别的播放器(QQ/网易云/Spotify)在这个字段里放什么**没有任何保证**,理论上可能撞上
//     一个真实的 Apple 目录 ID。所以除了 bundle id 必须是 Apple Music,拿回来的结果还要
//     **自校验**:曲目名和专辑名都得对上本地标签,对不上就当没有这个锚点。
//
// 自校验顺带解决了系统信息的"脏快照"(见 enrich.go 的 observeWrongDuration:换曲
// 预载窗口里它会把**下一首**的时长和当前曲目的标题拼进同一份快照)。两种情形都安全:
// uniqueIdentifier 跟着当前曲目 → 校验通过 → 用它的权威时长把脏时长顶掉;跟着下一首 →
// 曲目名对不上(逐字比对,同名的兄弟轨再核音轨号,见 appleCatalogAnchor)→ 锚点作废、退回现状
// (30 秒去抖那条防线照旧)。
const (
	// appleCatalogMaxPlausibleID:目录 ID 的合理上界。现役 ID 是 10 位数量级,留三个数量级
	// 余量。本地持久 ID 是满量程 64 位,正数那一半靠这条挡掉绝大部分。
	appleCatalogMaxPlausibleID = 1_000_000_000_000
	// appleCatalogMaxMisses:同一个 ID 查空多少次之后不再试。查空的原因可能是"这就不是
	// 目录 ID"(永远查不到)也可能是网络抖动,给几次机会就够。刻意**不落盘**这个计数——
	// 跟 mbPrimaryNameCache 只落盘查到了的条目同一个理由(见那边注释)。
	appleCatalogMaxMisses = 3
)

// appleCatalogTrack 是一条 Apple 目录曲目的权威元数据。字段名对齐 iTunes Search API 的
// 语义,不是我们自己的抽象。
//
// 跟 apple.go 的 itunesResult **刻意分开**,不是重复实现:那个是"封面 + 跳转链接"的匹配
// 结果(TrackViewURL/ArtworkURL100),来自**全文搜索**(itunesSearch)或**专辑曲目表**
// (itunesLookupTracks,entity=song),身份靠 artist/title/album 文本模糊对齐;这个是"这次
// 播放的到底是目录里哪一条"的**按 ID 精确查**结果,多带 ArtistName/AlbumArtist/DurationSecs
// 三个那边用不到的字段,而身份是 ID 认的。两者的可信度等级不一样,别合并。
type appleCatalogTrack struct {
	TrackName string `json:"track_name"`
	// ArtistName:曲目级署名。可能是客串者(演唱会嘉宾、群星合辑里的某位)。
	ArtistName string `json:"artist_name"`
	// AlbumArtist:专辑级署名(collectionArtistName)。iTunes **只在它与曲目署名不同时**
	// 才给这个字段——所以它非空本身就是"这首歌的署名跟专辑主人不是一个人"的信号,正是
	// 歌词检索最该多试一个名字的场合。
	AlbumArtist  string  `json:"album_artist,omitempty"`
	AlbumName    string  `json:"album_name"`
	AlbumID      int64   `json:"album_id"`
	DurationSecs float64 `json:"duration_secs"`
	// TrackNumber:这条曲目在专辑里的序号。**只作自校验用** —— 同一张专辑上「去掉括号后
	// 同名」的兄弟轨(甚至连括号都不用剥的完全同名轨)靠曲目名和专辑名分不开,序号能。
	TrackNumber int `json:"track_number,omitempty"`
	// TrackViewURL:答话那个商店里这条曲目的 Apple Music 页(lookup 的 trackViewUrl,形如
	// https://music.apple.com/cn/album/<名>/<专辑 ID>?i=<曲目 ID>&uo=4)。歌词缓存的 apple_music_url 优先用它,
	// 见 appleCatalogLinkFor。较早落盘的条目没有这个字段:播到时 prefetchAppleCatalogTrackLink 补,
	// 存量由 applecataloglink.go 的迁移批量补。
	TrackViewURL string `json:"track_view_url,omitempty"`
}

var (
	appleCatalogMu       sync.Mutex
	appleCatalogCache    = map[string]appleCatalogTrack{} // key = 十进制 track id
	appleCatalogPath     string                           // 空 = 只用内存(单测/一次性子命令)
	appleCatalogDirty    bool
	appleCatalogInflight = map[int64]bool{}
	appleCatalogMisses   = map[int64]int{}
	// appleCatalogByTrack:已校验通过的锚点按"归一标题|归一专辑"建的索引。给歌词检索那
	// 一侧用——它拿不到 uniqueIdentifier(trackEnrichment 的签名里没有,而为了这个把参数
	// 从 5 个串到 4 层深处不值得),但它手里有 title/album,查这份索引就够。跟
	// appleMusicMatchCached 是同一种"按 (artist,title,album) 问一个包级缓存"的形状。
	appleCatalogByTrack = map[string]appleCatalogTrack{}
)

func appleCatalogIndexKey(title, album string) string {
	return normLoose(title) + "|" + normLoose(album)
}

// appleCatalogAlbumIDFor:按"归一标题|归一专辑"取这首歌所属的**目录专辑 ID**(collectionId)。
// 动态封面(motioncover.go)要的就是这个——那份资源是按**专辑**挂的,不是按曲目。
//
// 两级查找跟 appleCatalogSearchIdentities 一样:先查播放路径填的索引,再退回扫落盘缓存
// (一次性子命令里索引是空的,理由见那边注释)。**只认已校验过的锚点**——索引与缓存里的条目
// 都经过 appleCatalogAnchor 的曲目名/专辑名自校验,所以这里拿到的 ID 是可信的;刻意不提供
// "拿 artist/album 去搜一个专辑 ID"的退路,理由见 motioncover.go 文件头 1。
//
// artist 是这条记录的本地署名,锚点的署名得对得上它(appleCatalogArtistFits)才算:索引键只有「标题|专辑」,
// 别人专辑里的同名歌(不同歌手同名专辑里的同一首歌)会撞到同一个键上,
// 拿到别人专辑的 ID,而锚点来的 ID 在动态封面那边是免图像校验直接采用的。artist 为空 = 调用方就是 Apple Music
// 自己那条路(锚点本来就是它这一首的),不核。
func appleCatalogAlbumIDFor(artist, title, album string) (int64, bool) {
	appleCatalogMu.Lock()
	defer appleCatalogMu.Unlock()
	want := appleCatalogIndexKey(title, album)
	if t, ok := appleCatalogByTrack[want]; ok && t.AlbumID > 0 && appleCatalogArtistFits(artist, t) {
		return t.AlbumID, true
	}
	for _, c := range appleCatalogCacheByKeyLocked(want) {
		if c.AlbumID > 0 && appleCatalogArtistFits(artist, c) {
			return c.AlbumID, true
		}
	}
	return 0, false
}

// appleCatalogLinkFor:这首歌已校验锚点的 Apple Music 页,歌词缓存的 apple_music_url 有它就用它。没有锚点、署名或时长
// 对不上、或锚点是较早落盘的还没有页面地址时返回空串,调用方退回按歌名搜出来的链接(appleMusicMatch.url)。
//
// 别把顺序倒过来:中国区 search 接口对任何歌都回 0 条,按歌名搜到的是别的商店的条目,版本和商店都可能跟实际放的
// 不是同一条;锚点是播放器报的目录 ID 按 ID 查回来的(见 03 章决策 28)。查找跟 appleCatalogAlbumIDFor
// 同一套:先播放路径填的索引,再按归一键扫落盘缓存,署名得对得上;没报专辑名的不查(索引本来就不收)。
// 同一个键下的几条按时长挑,见 pickAppleCatalogAnchor。
func appleCatalogLinkFor(artist, title, album string, durationSecs float64) string {
	if strings.TrimSpace(album) == "" {
		return ""
	}
	appleCatalogMu.Lock()
	defer appleCatalogMu.Unlock()
	want := appleCatalogIndexKey(title, album)
	var fits []appleCatalogTrack
	if t, ok := appleCatalogByTrack[want]; ok && appleCatalogArtistFits(artist, t) {
		fits = append(fits, t)
	} else {
		for _, c := range appleCatalogCacheByKeyLocked(want) {
			if appleCatalogArtistFits(artist, c) {
				fits = append(fits, c)
			}
		}
	}
	if i := pickAppleCatalogAnchor(fits, durationSecs); i >= 0 {
		return fits[i].TrackViewURL
	}
	return ""
}

// appleCatalogAnchorDurationTolerance:按时长挑锚点时,条目时长跟锚点权威时长差多少以内算同一条录音。同一张专辑上
// 完全同名的几条靠它分开;别的播放器报的时长跟 Apple 的常差零点几秒到一秒多,不能再收紧。
const appleCatalogAnchorDurationTolerance = 2.0

// pickAppleCatalogAnchor:同一个「归一标题|归一专辑」下署名对得上的几条锚点里,挑这一条录音的,返回下标;挑不出返回 -1。
// 时长已知时只认差 appleCatalogAnchorDurationTolerance 以内的、取最接近的;时长未知时只有一条才认(几条分不出是哪一版)。
// 纯函数。
func pickAppleCatalogAnchor(fits []appleCatalogTrack, durationSecs float64) int {
	if durationSecs <= 0 {
		if len(fits) == 1 {
			return 0
		}
		return -1
	}
	best, bestDiff := -1, 0.0
	for i, t := range fits {
		if t.DurationSecs <= 0 {
			continue
		}
		if d := math.Abs(t.DurationSecs - durationSecs); d <= appleCatalogAnchorDurationTolerance && (best < 0 || d < bestDiff) {
			best, bestDiff = i, d
		}
	}
	return best
}

// appleCatalogKeyIndex:appleCatalogCache 按"归一标题|归一专辑"分好的桶,给上面和 appleCatalogSearchIdentities
// 的退化扫描用。不分桶的话每次都要把整份缓存逐条归一一遍,调用方(trackEnrichment 那一侧)手里还拿着 enrichMu,
// 缓存大了会拖住所有等 enrichMu 的人。写入点清空它;换了整份 map(加载、单测直接赋值)或条目数变了也整份重建。
var (
	appleCatalogKeyIndex    map[string][]appleCatalogTrack
	appleCatalogKeyIndexOf  uintptr
	appleCatalogKeyIndexLen int
)

// appleCatalogCacheByKeyLocked:调用方持有 appleCatalogMu。
func appleCatalogCacheByKeyLocked(want string) []appleCatalogTrack {
	id := reflect.ValueOf(appleCatalogCache).Pointer()
	if appleCatalogKeyIndex == nil || appleCatalogKeyIndexOf != id || appleCatalogKeyIndexLen != len(appleCatalogCache) {
		idx := make(map[string][]appleCatalogTrack, len(appleCatalogCache))
		ids := make([]string, 0, len(appleCatalogCache))
		for k := range appleCatalogCache {
			ids = append(ids, k)
		}
		// 固定顺序:同一个键下有多条时,谁先被选中不随 map 遍历次序变。
		sort.Strings(ids)
		for _, k := range ids {
			c := appleCatalogCache[k]
			key := appleCatalogIndexKey(c.TrackName, c.AlbumName)
			idx[key] = append(idx[key], c)
		}
		appleCatalogKeyIndex, appleCatalogKeyIndexOf, appleCatalogKeyIndexLen = idx, id, len(appleCatalogCache)
	}
	return appleCatalogKeyIndex[want]
}

// appleCatalogArtistFits:本地署名跟这条目录曲目是不是同一位(曲目署名或专辑署名任一对得上)。本地署名为空不核。
func appleCatalogArtistFits(local string, t appleCatalogTrack) bool {
	if strings.TrimSpace(local) == "" {
		return true
	}
	return artistMatches(local, t.ArtistName) || (t.AlbumArtist != "" && artistMatches(local, t.AlbumArtist))
}

// loadAppleCatalogCache/saveAppleCatalogCache:整份 map 序列化 + 临时文件原子改名,跟
// loadMBPrimaryNameCache 同一套。目录 ID → 元数据是**不变映射**(ID 一旦发布就不会改指
// 别的曲目),所以这份缓存永久有效、没有 TTL;只落盘查到了的条目。
func loadAppleCatalogCache(path string) {
	appleCatalogMu.Lock()
	appleCatalogPath = path
	appleCatalogMu.Unlock()
	data, err := os.ReadFile(path)
	if err != nil {
		noteFileErr("read", path, err)
		return
	}
	var m map[string]appleCatalogTrack
	if err := json.Unmarshal(data, &m); err == nil && m != nil {
		appleCatalogMu.Lock()
		appleCatalogCache = m
		appleCatalogMu.Unlock()
		noteCacheLoaded(path, fmt.Sprintf("%d Apple catalog tracks", len(m)))
	}
}

// appleCatalogSaveMu / appleStorefrontArtistSaveMu / appleStorefrontTitleSaveMu:这三份缓存各自的「取快照 + 落盘」
// 串行锁。数据锁只护住取快照那一刻,两个保存方并发时后取快照的可能先写完、再被先取的那份旧快照盖回去;
// 写失败时 dirty 也已经清掉,改动要等下一次无关改动才有机会落盘。锁顺序:保存锁在外、数据锁在内。
var (
	appleCatalogSaveMu          sync.Mutex
	appleStorefrontArtistSaveMu sync.Mutex
	appleStorefrontTitleSaveMu  sync.Mutex
)

func saveAppleCatalogCache() {
	appleCatalogSaveMu.Lock()
	defer appleCatalogSaveMu.Unlock()
	appleCatalogMu.Lock()
	if !appleCatalogDirty || appleCatalogPath == "" {
		appleCatalogMu.Unlock()
		return
	}
	data, err := json.Marshal(appleCatalogCache)
	appleCatalogDirty = false
	path := appleCatalogPath
	appleCatalogMu.Unlock()
	if err != nil {
		return
	}
	if err := writeFileAtomic(path, data); err != nil {
		slog.Error("save apple catalog cache", "err", err)
		appleCatalogMu.Lock()
		appleCatalogDirty = true
		appleCatalogMu.Unlock()
	}
}

// appleCatalogPlausibleID:这个 uniqueIdentifier 值有没有可能是目录 ID。见文件头 1。
func appleCatalogPlausibleID(trackID int64) bool {
	return trackID > 0 && trackID < appleCatalogMaxPlausibleID
}

// appleLibraryCatalogTrackID:Apple Music 从资料库放目录音频(订阅 / 购买)时,系统报的 uniqueIdentifier 是资料库 persistent ID,
// 不是目录 ID(正负都有,见 02 章决策 11)。按锚点缓存里核对过的条目认目录 ID:署名、专辑对得上、时长差
// appleCatalogAnchorDurationTolerance 以内(appleCatalogLinkFor),再逐字核曲名、专辑、音轨号(appleCatalogAnchorVerified)。
// 时长必须已知:身份不是播放器给的,同一张专辑上同名的几条只能靠时长分。缓存里没有这一条、或较早落盘的锚点没有页面地址时认不出。
// 调用方必须已经确认放的是目录音频(App 的 apple_catalog_stream),本地文件、上传的曲目不走这里。见 02 章决策 197。
func appleLibraryCatalogTrackID(bundleID string, trackNumber int, artist, title, album string, durationSecs float64) (int64, bool) {
	if bundleID != appleMusicBundleID || durationSecs <= 0 {
		return 0, false
	}
	id, err := strconv.ParseInt(appleCatalogIDFromURL(appleCatalogLinkFor(artist, title, album, durationSecs)), 10, 64)
	if err != nil || !appleCatalogPlausibleID(id) {
		return 0, false
	}
	t, ok := appleCatalogTrackCachedOnly(id)
	if !ok {
		return 0, false
	}
	if _, ok := appleCatalogAnchorVerified(t, trackNumber, title, album); !ok {
		return 0, false
	}
	return id, true
}

// appleCatalogLookupURL 只为单测可改。
var appleCatalogLookupURL = "https://itunes.apple.com/lookup"

// appleCatalogLookup 打一次 iTunes lookup。只在**查到了**时返回 ok=true 并写缓存。answered = Apple 这次真的答了
// (200 且解得开):只有答了、却没有这条曲目,才算「这不是目录 ID」的一次证据;403 / 429、本地出站闸拦下、超时
// 都只是没问成。
//
// 先问中国区;中国区答了、却没有这条,再问美区。外区账号播的是中国区没上架的曲目,只问中国区的话这些曲目
// 永远立不起锚点(还会被当成「不是目录 ID」计 miss);美区答回来的写法就是外区 Music.app 报给系统的那份,
// 锚点照样逐字核对本地标签(appleCatalogAnchorVerified),写法对不上立不起,不会拿错。
func appleCatalogLookup(trackID int64) (t appleCatalogTrack, ok, answered bool) {
	for _, sf := range []string{"cn", "us"} {
		if t, ok, answered = appleCatalogLookupIn(trackID, sf); ok || !answered {
			return t, ok, answered
		}
	}
	return appleCatalogTrack{}, false, true
}

func appleCatalogLookupIn(trackID int64, storefront string) (t appleCatalogTrack, ok, answered bool) {
	u := fmt.Sprintf("%s?id=%d&country=%s", appleCatalogLookupURL, trackID, storefront)
	req, err := http.NewRequest(http.MethodGet, u, nil)
	if err != nil {
		return appleCatalogTrack{}, false, false
	}
	req.Header.Set("User-Agent", "Mozilla/5.0")
	resp, err := doHTTPTracked(&http.Client{Timeout: 5 * time.Second}, req)
	if err != nil {
		return appleCatalogTrack{}, false, false
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return appleCatalogTrack{}, false, false
	}
	var r struct {
		Results []struct {
			WrapperType          string  `json:"wrapperType"`
			TrackName            string  `json:"trackName"`
			ArtistName           string  `json:"artistName"`
			CollectionArtistName string  `json:"collectionArtistName"`
			CollectionName       string  `json:"collectionName"`
			CollectionID         int64   `json:"collectionId"`
			TrackNumber          int     `json:"trackNumber"`
			TrackTimeMillis      float64 `json:"trackTimeMillis"`
			TrackViewURL         string  `json:"trackViewUrl"`
		} `json:"results"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&r); err != nil {
		return appleCatalogTrack{}, false, false
	}
	for _, it := range r.Results {
		// wrapperType 必须是 track:同一个 id 空间里还有 collection/artist,
		// 拿一张专辑的元数据当曲目用会得出完全错误的时长。
		if it.WrapperType != "track" || it.TrackName == "" {
			continue
		}
		t := appleCatalogTrack{
			TrackName:    cleanMediaTag(it.TrackName),
			ArtistName:   cleanMediaTag(it.ArtistName),
			AlbumArtist:  cleanMediaTag(it.CollectionArtistName),
			AlbumName:    cleanMediaTag(it.CollectionName),
			AlbumID:      it.CollectionID,
			TrackNumber:  it.TrackNumber,
			DurationSecs: it.TrackTimeMillis / 1000,
			TrackViewURL: it.TrackViewURL,
		}
		appleCatalogMu.Lock()
		appleCatalogCache[fmt.Sprint(trackID)] = t
		appleCatalogKeyIndex = nil
		appleCatalogDirty = true
		appleCatalogMu.Unlock()
		saveAppleCatalogCache()
		return t, true, true
	}
	return appleCatalogTrack{}, false, true
}

// appleCatalogTrackCachedOnly 只读缓存,永不发请求——给 poll 主循环用。
func appleCatalogTrackCachedOnly(trackID int64) (appleCatalogTrack, bool) {
	appleCatalogMu.Lock()
	defer appleCatalogMu.Unlock()
	t, ok := appleCatalogCache[fmt.Sprint(trackID)]
	return t, ok
}

// prefetchAppleCatalogTrack 后台补一次 lookup。**刻意异步**:调用方是 poll 主循环
// (5 秒一轮,同时负责播放位置跟踪),在那条路径上同步等一次对外 HTTP 是把网络抖动直接
// 变成"进度卡住"——这个项目已经为同一个理由把 poll() 的对外提交异步化过一次。
// 这一轮先按现状走,下一轮(5 秒后)缓存就热了。
func prefetchAppleCatalogTrack(trackID int64) {
	if !appleCatalogPlausibleID(trackID) {
		return
	}
	appleCatalogMu.Lock()
	if appleCatalogInflight[trackID] || appleCatalogMisses[trackID] >= appleCatalogMaxMisses {
		appleCatalogMu.Unlock()
		return
	}
	if _, ok := appleCatalogCache[fmt.Sprint(trackID)]; ok {
		appleCatalogMu.Unlock()
		return
	}
	appleCatalogInflight[trackID] = true
	appleCatalogMu.Unlock()

	go func() {
		_, ok, answered := appleCatalogLookup(trackID)
		appleCatalogMu.Lock()
		delete(appleCatalogInflight, trackID)
		// 只有 Apple 真的答了「没有」才计一次:lookup 端点被限流时出站闸会拦上一到五分钟,poll 每 5 秒一拍,
		// 三次额度十几秒就烧光,这个 ID 在这个进程里就再也不查了(电台权威时长、按 ID 取词、动态封面全没了)。
		if !ok && answered {
			appleCatalogMisses[trackID]++
		}
		appleCatalogMu.Unlock()
	}()
}

// appleCatalogLinkRefetched:这个进程里已经为补页面地址重查过、Apple 也答了的锚点 ID,不再查第二次。
var appleCatalogLinkRefetched = map[int64]bool{}

// prefetchAppleCatalogTrackLink:缓存里有这条锚点、但它是较早落盘的、没有 TrackViewURL 时,后台按 ID 重查一次补上
// (appleCatalogLookup 把整条连同页面地址重新写进缓存;ID → 元数据是不变映射,覆盖无损)。同 prefetchAppleCatalogTrack
// 异步、共用在飞去重;限流 / 超时没问成的不记,下次播到再试。
func prefetchAppleCatalogTrackLink(trackID int64) {
	if !appleCatalogLinkRefetchWanted(trackID) {
		return
	}
	go refetchAppleCatalogTrackLink(trackID)
}

// appleCatalogLinkRefetchWanted:要不要为这条锚点补页面地址,要的话同时占住在飞位。
func appleCatalogLinkRefetchWanted(trackID int64) bool {
	if !appleCatalogPlausibleID(trackID) {
		return false
	}
	appleCatalogMu.Lock()
	defer appleCatalogMu.Unlock()
	c, cached := appleCatalogCache[fmt.Sprint(trackID)]
	if !cached || c.TrackViewURL != "" || appleCatalogInflight[trackID] || appleCatalogLinkRefetched[trackID] {
		return false
	}
	appleCatalogInflight[trackID] = true
	return true
}

// refetchAppleCatalogTrackLink:补页面地址那一次查询本体,释放在飞位。调用方先经 appleCatalogLinkRefetchWanted 占位。
func refetchAppleCatalogTrackLink(trackID int64) {
	_, _, answered := appleCatalogLookup(trackID)
	appleCatalogMu.Lock()
	delete(appleCatalogInflight, trackID)
	if answered {
		appleCatalogLinkRefetched[trackID] = true
	}
	appleCatalogMu.Unlock()
}

// appleCatalogIDPlayers:catalog_track_id 可能是 Apple 目录曲目 ID 的播放器。Apple Music 报的是系统 uniqueIdentifier(资料库曲目
// 不是目录 ID,见文件头 1);Serato DJ 报的是它 Apple Music 流媒体曲目 `streaming://apple_music/<id>` 里的 id,App 只在这种曲目上写。
// 别的播放器的曲目编号不是 Apple 目录 ID,不进这张表。见 02 章决策 309。
var appleCatalogIDPlayers = map[string]bool{appleMusicBundleID: true, seratoDJBundleID: true}

// appleCatalogAnchor 给出"这次播放的到底是 Apple 目录里哪一条"的**已校验**锚点。
// 缓存没命中时不阻塞:发一次后台补取、本轮返回 ok=false。
//
// 校验(见文件头 2)要求曲目名和专辑名都对上本地标签。本地没有专辑标签时只校曲目名
// ——Apple Music 走这条路径时专辑标签为空极罕见,不值得为它整条作废。
func appleCatalogAnchor(bundleID string, trackID int64, localTrackNumber int, localTitle, localAlbum string) (appleCatalogTrack, bool) {
	if !appleCatalogIDPlayers[bundleID] || localTitle == "" {
		return appleCatalogTrack{}, false
	}
	if !appleCatalogPlausibleID(trackID) {
		noteAppleCatalogUnanchorable(localTitle, localAlbum)
		return appleCatalogTrack{}, false
	}
	t, ok := appleCatalogTrackCachedOnly(trackID)
	if !ok {
		prefetchAppleCatalogTrack(trackID)
		return appleCatalogTrack{}, false
	}
	t, ok = appleCatalogAnchorVerified(t, localTrackNumber, localTitle, localAlbum)
	if !ok {
		noteAppleCatalogUnanchorable(localTitle, localAlbum)
	}
	return t, ok
}

// appleCatalogUnanchorable:这台机器上已经确定**立不起**目录锚点的"归一标题|归一专辑"(本地导入的文件、
// 目录元数据核对不上)。给同专辑预取那头的等待用:换曲那一刻它要最多等 appleAlbumAnchorWait 让锚点
// 就绪,锚点根本不会来的那些曲目每次换曲都白等满这一段。只在进程内记,条目太多整份清掉重来。
var (
	appleCatalogUnanchorableMu sync.Mutex
	appleCatalogUnanchorable   = map[string]bool{}
)

const appleCatalogUnanchorableMax = 2048

func noteAppleCatalogUnanchorable(title, album string) {
	if strings.TrimSpace(album) == "" {
		return
	}
	key := appleCatalogIndexKey(title, album)
	appleCatalogUnanchorableMu.Lock()
	if len(appleCatalogUnanchorable) >= appleCatalogUnanchorableMax {
		appleCatalogUnanchorable = map[string]bool{}
	}
	appleCatalogUnanchorable[key] = true
	appleCatalogUnanchorableMu.Unlock()
}

// appleCatalogCannotAnchor:这首已经确定立不起锚点(没报专辑名的一律立不起,见下面写索引那一处)。
func appleCatalogCannotAnchor(title, album string) bool {
	if strings.TrimSpace(album) == "" {
		return true
	}
	appleCatalogUnanchorableMu.Lock()
	defer appleCatalogUnanchorableMu.Unlock()
	return appleCatalogUnanchorable[appleCatalogIndexKey(title, album)]
}

// appleCatalogAnchorVerified:目录元数据已在缓存里,逐项跟本地标签核对,通过了写索引。
func appleCatalogAnchorVerified(t appleCatalogTrack, localTrackNumber int, localTitle, localAlbum string) (appleCatalogTrack, bool) {
	// 曲目名用**逐字同名**,不是 lyricTitleAccepted:那个函数的第二档会把双方各自 stripParens
	// 之后再比相等 —— 于是同一张专辑上的括号兄弟轨(「X」与「X (Original Version)」)互相判等,
	// 而专辑名又必然相同,锚点照样"成立",把差 40~47% 的时长当成权威值(实测两张专辑上都有)。
	// 文件头那句"曲目名对不上 → 锚点作废"只有逐字比才成立:下一首是同专辑的括号兄弟轨时,宽松比
	// 就"对得上"了。锚点是**按 ID 认身份**的,压根不需要歌词检索那套宽松匹配。
	if normLoose(t.TrackName) == "" || normLoose(t.TrackName) != normLoose(localTitle) {
		return appleCatalogTrack{}, false
	}
	if localAlbum != "" && albumScore(t.AlbumName, localAlbum) < 100 {
		return appleCatalogTrack{}, false
	}
	// 音轨号交叉核对:逐字同名也挡不住**完全同名**的兄弟轨(实测有专辑的第 1 首和第 17 首同名,
	// 时长差 10 秒多)。两边都拿得到序号时必须相等;有一边没有就跳过这一条(不把"缺证据"当"反证据")。
	if localTrackNumber > 0 && t.TrackNumber > 0 && localTrackNumber != t.TrackNumber {
		return appleCatalogTrack{}, false
	}
	// 本地没有专辑标签时不写索引:键会退化成「标题|」,之后任何没报专辑名的同名曲目(MV、别的播放器)都会撞上。
	if localAlbum != "" {
		appleCatalogMu.Lock()
		appleCatalogByTrack[appleCatalogIndexKey(localTitle, localAlbum)] = t
		appleCatalogMu.Unlock()
	}
	return t, true
}

// appleCatalogSearchIdentities 给歌词检索多几个**查询身份**:本地署名查不到东西时,
// 换 Apple 目录里的权威署名再试。
//
// 返回的两个名字语义不同,顺序也是有讲究的:
//   - AlbumArtist(专辑署名)放前面。它非空就意味着"这首歌的署名跟专辑主人不是一个人"
//     ——演唱会嘉宾、群星合辑、客串曲目,正是本地署名最容易跟各家歌词库对不上的那批(实测一首
//     演唱会嘉宾曲目按本地署名一条都召回不到,换专辑署名查,目标排第 1)。
//   - ArtistName(曲目署名)放后面,只在它跟本地标签写法不同时才算一个变体。
//
// 只当**检索身份**用,绝不回写 canonical_artist / 展示字段——跟 lyricPrimaryQueryArtist
// 同一条纪律(把展示署名换成别人就是错署名)。
func appleCatalogSearchIdentities(artist, title, album string) []string {
	appleCatalogMu.Lock()
	t, ok := appleCatalogByTrack[appleCatalogIndexKey(title, album)]
	if ok && !appleCatalogArtistFits(artist, t) {
		ok = false // 同名不同人,见 appleCatalogAlbumIDFor
	}
	if !ok {
		// 索引只由播放路径(appleCatalogAnchor)填,而 search-lyrics 是独立的一次性进程 ——
		// 它 loadAppleCatalogCache 读回来的是 appleCatalogCache,索引仍然是空的。
		// 不退化的话那次 load 就是**空操作**,手动搜索的名次会跟自动决策对不上。磁盘缓存里本来就有
		// track_name/album_name,按归一键分桶查一遍就够(appleCatalogCacheByKeyLocked)。
		for _, c := range appleCatalogCacheByKeyLocked(appleCatalogIndexKey(title, album)) {
			if appleCatalogArtistFits(artist, c) {
				t, ok = c, true
				break
			}
		}
	}
	appleCatalogMu.Unlock()
	if !ok {
		return nil
	}
	var out []string
	seen := map[string]bool{normLoose(artist): true}
	for _, cand := range []string{t.AlbumArtist, t.ArtistName} {
		n := normLoose(cand)
		if cand == "" || n == "" || seen[n] {
			continue
		}
		seen[n] = true
		out = append(out, cand)
	}
	return out
}

// appleStorefrontArtistCache 按"艺人|专辑"缓存 appleStorefrontArtistIdentities 的结果——
// 跟 mbPrimaryNameCache(musicbrainz.go)同一套持久化模式和同一条设计取舍:只落盘
// **查到了**的条目,查空的只留在内存里(避免一次偶发的网络抖动/超时把这张专辑永久钉死
// 在"没有别的署名"上,下个进程还有机会重试)。没有手工别名表,每次搜索候选歌词都要多打 1~4 次
// iTunes 请求——这份缓存让**同一首歌第二次起**零网络请求,含"歌词管理"手动搜索这种每次都是
// 全新进程、内存缓存跨不过去的场景(跟 mbPrimaryNameCache 落盘的理由完全一样)。
var (
	appleStorefrontArtistMu    sync.Mutex
	appleStorefrontArtistCache = map[string][]string{}
	appleStorefrontArtistPath  string // 空 = 只用内存不持久化(单测/一次性子命令)
	appleStorefrontArtistDirty bool
)

// appleStorefrontAlbumKey:署名缓存的键、曲名缓存键的前两段。各段用 looseKeyPart:只有符号的专辑名(「?」)按 normLoose 拼是空段,
// 跟别的专辑撞键。lastfmcatalogsources.go 的 storefrontArtistAliasesCached 按同一个口径拼前缀,两处要一起改。
func appleStorefrontAlbumKey(artist, album string) string {
	return looseKeyPart(artist) + "|" + looseKeyPart(album)
}

// appleStorefrontArtistCacheVersion:落盘格式版本。v1 是裸 map,里面的署名**没有经过
// 「这首歌确实在那张专辑里」的核对**(见 appleStorefrontTrackMatches),实测装进过错人(日文 EP 对上了
// 别国歌手的同名 EP);v2 起整份换成 {"version":2,"entries":{…}},读到 v1 一律丢掉重查 —— 重查每张专辑只花一次,
// 比逐条甄别哪条是错的划算,也比只删已知那一条彻底。v2 的单曲 / EP 条目没核对署名(专辑名只是曲名时,别人的同名
// 单曲也对得上),读到 v2 只丢这些(dropSingleOrEPStorefrontEntries),其余照用;见 03 章决策 26。v3 里只靠后缀定位到的
// 单曲 / EP 可能收进了别人的署名(那时还不核对署名),读到 v3 同样只丢单曲 / EP 条目;见 09 章决策 511。v4 的键按 normLoose 拼,
// 只有符号的专辑名是空段、跟别的专辑撞在一起,读到 v4 丢掉专辑段为空的条目(dropEmptyAlbumStorefrontEntries)和收了同一种文字另一个名字的条目(dropForeignCreditStorefrontEntries);见 09 章决策 520。
const appleStorefrontArtistCacheVersion = 5

type appleStorefrontArtistFile struct {
	Version int                 `json:"version"`
	Entries map[string][]string `json:"entries"`
}

func loadAppleStorefrontArtistCache(path string) {
	appleStorefrontArtistPath = path
	data, err := os.ReadFile(path)
	if err != nil {
		noteFileErr("read", path, err)
		return
	}
	var f appleStorefrontArtistFile
	if err := json.Unmarshal(data, &f); err == nil && f.Version == appleStorefrontArtistCacheVersion && f.Entries != nil {
		appleStorefrontArtistMu.Lock()
		appleStorefrontArtistCache = f.Entries
		appleStorefrontArtistMu.Unlock()
		noteCacheLoaded(path, fmt.Sprintf("%d Apple storefront artist entries", len(f.Entries)))
		return
	}
	if err := json.Unmarshal(data, &f); err == nil && f.Version >= 2 && f.Version < appleStorefrontArtistCacheVersion && f.Entries != nil {
		kept, dropped := f.Entries, 0
		if f.Version < 4 {
			kept, dropped = dropSingleOrEPStorefrontEntries(kept)
		}
		dropped += dropEmptyAlbumStorefrontEntries(kept) + dropForeignCreditStorefrontEntries(kept)
		appleStorefrontArtistMu.Lock()
		appleStorefrontArtistCache = kept
		appleStorefrontArtistDirty = true
		appleStorefrontArtistMu.Unlock()
		log.Printf("cache: loaded %d v%d Apple storefront artist entries from %s, dropped %d stale entries (re-derived on demand)", len(kept), f.Version, path, dropped)
		return
	}
	var legacy map[string][]string
	if err := json.Unmarshal(data, &legacy); err == nil && legacy != nil {
		log.Printf("cache: discarding %d unverified v1 Apple storefront artist entries from %s (re-derived on demand with per-track verification)", len(legacy), path)
	}
}

// dropSingleOrEPStorefrontEntries 去掉专辑那段(键是「艺人|专辑」,都经 normLoose)以 single / ep 结尾的条目。
// 规整后分不出是不是「 - Single」后缀,宁可多丢几张专辑名恰好以这两个词结尾的,代价只是按需重查一次。纯函数。
func dropSingleOrEPStorefrontEntries(entries map[string][]string) (map[string][]string, int) {
	kept := make(map[string][]string, len(entries))
	dropped := 0
	for k, v := range entries {
		album := k
		if i := strings.LastIndex(k, "|"); i >= 0 {
			album = k[i+1:]
		}
		if strings.HasSuffix(album, "single") || strings.HasSuffix(album, "ep") {
			dropped++
			continue
		}
		kept[k] = v
	}
	return kept, dropped
}

// dropEmptyAlbumStorefrontEntries 删掉键里专辑段为空的条目(只有符号的专辑名按 normLoose 拼出来的旧键),返回删了几条。纯函数(就地改)。
func dropEmptyAlbumStorefrontEntries(entries map[string][]string) int {
	n := 0
	for k := range entries {
		if strings.HasSuffix(k, "|") {
			delete(entries, k)
			n++
		}
	}
	return n
}

// dropForeignCreditStorefrontEntries 删掉署名里有「跟键里的歌手同一种文字、又对不上」的条目(版本 5 之前译名曲名那条路
// 收进来的别人的署名,见 09 章决策 520),返回删了几条。认宽了只是这张专辑重查一次。纯函数(就地改)。
func dropForeignCreditStorefrontEntries(entries map[string][]string) int {
	n := 0
	for k, names := range entries {
		artist, _, ok := strings.Cut(k, "|")
		if !ok || artist == "" {
			continue
		}
		for _, name := range names {
			if !storefrontCreditFitsKeyArtist(artist, name) {
				delete(entries, k)
				n++
				break
			}
		}
	}
	return n
}

// storefrontCreditFitsKeyArtist:署名缓存里的一个署名跟键里的歌手段(looseKeyPart 过的,多人署名连成一串)对不对得上。
// 按 artistCreditParts 拆开逐个人比:文字系统不同,或归一化后(至少 2 个字)是歌手段的一部分,全部满足才算。纯函数。
func storefrontCreditFitsKeyArtist(keyArtist, credit string) bool {
	if appleStorefrontTranslatedCreditOK(keyArtist, credit) {
		return true
	}
	parts := artistCreditParts(credit)
	if len(parts) == 0 {
		return false
	}
	for _, p := range parts {
		pk := normLoose(p)
		if artistScriptDiffers(keyArtist, p) || (len([]rune(pk)) >= 2 && strings.Contains(keyArtist, pk)) {
			continue
		}
		return false
	}
	return true
}

func saveAppleStorefrontArtistCache() {
	appleStorefrontArtistSaveMu.Lock()
	defer appleStorefrontArtistSaveMu.Unlock()
	appleStorefrontArtistMu.Lock()
	if !appleStorefrontArtistDirty || appleStorefrontArtistPath == "" {
		appleStorefrontArtistMu.Unlock()
		return
	}
	keep := make(map[string][]string, len(appleStorefrontArtistCache))
	for k, v := range appleStorefrontArtistCache {
		if len(v) > 0 {
			keep[k] = v
		}
	}
	data, err := json.Marshal(appleStorefrontArtistFile{Version: appleStorefrontArtistCacheVersion, Entries: keep})
	appleStorefrontArtistDirty = false
	path := appleStorefrontArtistPath
	appleStorefrontArtistMu.Unlock()
	if err != nil {
		return
	}
	if err := writeFileAtomic(path, data); err != nil {
		slog.Error("save apple storefront artist cache", "err", err)
		appleStorefrontArtistMu.Lock()
		appleStorefrontArtistDirty = true
		appleStorefrontArtistMu.Unlock()
	}
}

// appleStorefrontTitleCache 按"艺人|专辑|曲名"缓存**这一首**在原产地商店的规范曲名 ——
// 跟 appleStorefrontArtistCache 是同一次 iTunes 查询的两个产物,但缓存粒度必然不同:署名是
// **专辑级**的(同一张专辑每首歌署名一样),曲名是**曲目级**的,所以分两份各按各的粒度落盘,
// 不合并成一份(合并就得让专辑级的键去装曲目级的值)。
//
// 病根见 appleStorefrontIdentitiesAndTitle 里取 canonicalTitle 那几行的注释。
//
// 跟署名缓存有一处**刻意不同**:这份连"查过了、本地写法就是规范的"这个空结论也落盘(署名那边
// 空值只留内存)。两者空值的含义不一样 —— 署名查空往往是"这张专辑在别的商店没有",留着下次
// 重试有意义;而曲名查空是**绝大多数歌的正常结论**(本地标签本来就是规范写法),不记下来的话
// 每首歌每次都要重新打两次 iTunes 请求。只在这一轮真的定位到过专辑(probed)时才记空串,
// 网络抖动那一轮不会把结论钉死。
var (
	appleStorefrontTitleMu    sync.Mutex
	appleStorefrontTitleCache = map[string]string{}
	// appleStorefrontTitleLegacy:版本 3 之前查到的曲名,还没按反证复核过。照常给人读(appleStorefrontCachedTitle),区服遍历
	// 再跑到这首时复核:这次又挑到它、被反证挡下才换掉,别的情况原样转进 appleStorefrontTitleCache。
	appleStorefrontTitleLegacy = map[string]string{}
	appleStorefrontTitlePath   string // 空 = 只用内存不持久化(单测/一次性子命令)
	appleStorefrontTitleDirty  bool
)

// 版本 2:华语歌的区服遍历在 CN 定位不到专辑时接着问 TW / HK(appleStorefrontIdentitiesAndTitle)。版本 1 的空结论是在更少的
// 商店里得出的,读入时丢掉、用到时重查。
// 版本 3:按时长挑的曲目有反证时不用(appleStorefrontPickContradiction / appleStorefrontPickShadowed)。版本 2 查到的曲名
// 没过这一关,读入时挪进 Legacy 等复核(appleStorefrontTitleLegacy);空结论照旧有效:新规则只会少用曲名。
// 版本 4:只靠「 - Single」「 - EP」后缀也能在原产地商店定位到换了文字写法的单曲(appleStorefrontAlbumScore)。专辑名带这两种
// 后缀的空结论可能是定位不到时得出的,读入时丢掉(dropSuffixAlbumEmptyTitles)、用到时重查;别的空结论照旧有效。见 09 章决策 508。
// 版本 5:本地歌名带汉字 / 假名 / 谚文、店面曲名没有的(appleStorefrontTranslatedTitle)要核署名,只有符号的专辑名不再给分,
// 键的各段改用 looseKeyPart。这个方向的曲名结论和专辑段、曲名段为空的旧键读入时丢掉(dropStaleStorefrontTitles)、用到时重查:
// 这个方向的店面是基线美区,重查拿得回对的那些。见 09 章决策 520。
const appleStorefrontTitleCacheVersion = 5

type appleStorefrontTitleFile struct {
	Version int               `json:"version"`
	Entries map[string]string `json:"entries"`
	Legacy  map[string]string `json:"legacy,omitempty"`
}

// dropSuffixAlbumEmptyTitles 删掉 entries 里专辑名以「 - Single」「 - EP」结尾的空结论(键的专辑段按 normLoose 以 single / ep 结尾,
// 认宽了只是多重查一遍),返回删了几条。纯函数(就地改 entries)。
func dropSuffixAlbumEmptyTitles(entries map[string]string) int {
	n := 0
	for k, v := range entries {
		parts := strings.SplitN(k, "|", 3)
		if v != "" || len(parts) != 3 {
			continue
		}
		if strings.HasSuffix(parts[1], "single") || strings.HasSuffix(parts[1], "ep") {
			delete(entries, k)
			n++
		}
	}
	return n
}

// dropStaleStorefrontTitles 删掉 entries 里版本 5 不再认的条目:专辑段或曲名段为空的旧键,和曲名段带汉字 / 假名 / 谚文、
// 结论一个都没有的(appleStorefrontTranslatedTitle 那个方向)。返回删了几条。纯函数(就地改 entries,nil 照常)。
func dropStaleStorefrontTitles(entries map[string]string) int {
	n := 0
	for k, v := range entries {
		parts := strings.SplitN(k, "|", 3)
		if len(parts) != 3 {
			continue
		}
		if parts[1] == "" || parts[2] == "" || (v != "" && appleStorefrontTranslatedTitle(parts[2], v)) {
			delete(entries, k)
			n++
		}
	}
	return n
}

// splitStorefrontTitleConclusions 把 entries 里查到了曲名的条目挪出来返回,entries 只剩空结论。纯函数(就地改 entries)。
func splitStorefrontTitleConclusions(entries map[string]string) map[string]string {
	out := map[string]string{}
	for k, v := range entries {
		if v != "" {
			out[k] = v
			delete(entries, k)
		}
	}
	return out
}

func loadAppleStorefrontTitleCache(path string) {
	appleStorefrontTitlePath = path
	data, err := os.ReadFile(path)
	if err != nil {
		noteFileErr("read", path, err)
		return
	}
	var f appleStorefrontTitleFile
	if err := json.Unmarshal(data, &f); err != nil || f.Entries == nil {
		return
	}
	migrated := false
	legacy := f.Legacy
	switch f.Version {
	case appleStorefrontTitleCacheVersion:
	case 1, 2, 3, 4:
		if f.Version == 1 {
			for k, v := range f.Entries {
				if v == "" {
					delete(f.Entries, k)
				}
			}
		}
		if f.Version < 3 {
			legacy = splitStorefrontTitleConclusions(f.Entries)
			log.Printf("cache: %d storefront title conclusions from %s await re-checking", len(legacy), path)
		}
		if f.Version < 4 {
			if n := dropSuffixAlbumEmptyTitles(f.Entries); n > 0 {
				log.Printf("cache: %d empty storefront title conclusions for singles / EPs from %s dropped for re-checking", n, path)
			}
		}
		if n := dropStaleStorefrontTitles(f.Entries) + dropStaleStorefrontTitles(legacy); n > 0 {
			log.Printf("cache: %d translated or symbol-keyed storefront title conclusions from %s dropped for re-checking", n, path)
		}
		migrated = true
	default:
		return
	}
	if legacy == nil {
		legacy = map[string]string{}
	}
	appleStorefrontTitleMu.Lock()
	appleStorefrontTitleCache = f.Entries
	appleStorefrontTitleLegacy = legacy
	if migrated {
		appleStorefrontTitleDirty = true
	}
	appleStorefrontTitleMu.Unlock()
	noteCacheLoaded(path, fmt.Sprintf("%d Apple storefront title entries", len(f.Entries)))
}

func saveAppleStorefrontTitleCache() {
	appleStorefrontTitleSaveMu.Lock()
	defer appleStorefrontTitleSaveMu.Unlock()
	appleStorefrontTitleMu.Lock()
	if !appleStorefrontTitleDirty || appleStorefrontTitlePath == "" {
		appleStorefrontTitleMu.Unlock()
		return
	}
	entries := make(map[string]string, len(appleStorefrontTitleCache))
	for k, v := range appleStorefrontTitleCache {
		entries[k] = v
	}
	legacy := make(map[string]string, len(appleStorefrontTitleLegacy))
	for k, v := range appleStorefrontTitleLegacy {
		legacy[k] = v
	}
	data, err := json.Marshal(appleStorefrontTitleFile{Version: appleStorefrontTitleCacheVersion, Entries: entries, Legacy: legacy})
	appleStorefrontTitleDirty = false
	path := appleStorefrontTitlePath
	appleStorefrontTitleMu.Unlock()
	if err != nil {
		return
	}
	if err := writeFileAtomic(path, data); err != nil {
		slog.Error("save apple storefront title cache", "err", err)
		appleStorefrontTitleMu.Lock()
		appleStorefrontTitleDirty = true
		appleStorefrontTitleMu.Unlock()
	}
}

// appleStorefrontArtistIdentities 给歌词检索多几个**查询身份**,不需要 MusicBrainz、
// 不需要任何手工登记表:同一张专辑在 Apple Music 不同区域商店(CN/US)的曲目署名经常
// 不一样——国际艺名歌手最典型(中文名 / 英文名)——这条直接复用 iTunes Search 本来
// 就会回、只是一直没被解码的 artistName 字段,通用地对**任何**歌手生效。
//
// 查询词全程用同一个字符串(艺人+专辑名,不需要预先知道换成什么名字去查),country=CN 时曲目署名
// 回中文名,country=US 时回英文名——iTunes 自己按商店把这个字段本地化了。跟
// resolveAppleMusicMatchViaAlbum 同一套"按专辑名搜、精确定位到 collectionId 后拿完整曲目表"技巧
// (比按标题全文搜索准,见那边注释),但目的不同,刻意不合并:那边要的是"这首歌"的封面/链接,
// 这边要的是"这张专辑在各商店的署名怎么写"。
//
// 只在 album 非空时生效(跟 resolveAppleMusicMatchViaAlbum 一样)——这条技巧的核心就是
// 靠专辑名精确定位,没有专辑名没法做这件事。
//
// 两道门,挡住「日文歌匹配到同名 EP 的韩国歌手」这类错配:
//   - **挑中的专辑里必须真的有这首歌**(appleStorefrontTrackMatches:时长在容差内,且曲名归一相等或跨文字系统),
//     只取**对上的那一首**的署名。只按专辑名挑最像的那张、不核对歌手或曲目的话,日文 EP 在 US 商店(不上架)
//     会对上别国歌手的同名 EP,那位歌手被当成别名落盘、整张 EP 每首歌的别名轮都拿它白查四个源。
//   - **问哪些商店按文字系统定**(appleStorefrontsFor):基线 CN / US,署名 / 曲名 / 专辑名或首轮歌词正文里出现假名
//     → JP、谚文 → KR、西里尔 → RU、泰文 → TH、繁体汉字 → TW。日文歌只问 CN / US 是永远找不到原专辑的。
func appleStorefrontArtistIdentities(ctx context.Context, artist, title, album string, durationSecs float64, lyricSamples []string) []string {
	names, _, _ := appleStorefrontIdentitiesAndTitle(ctx, artist, title, album, durationSecs, lyricSamples)
	return names
}

// appleStorefrontCachedTitle:区服遍历对这首歌已经下过的规范曲名结论,只读缓存、不打请求。ok = 有结论(可能是空串,
// 含义同 appleStorefrontTitleCache)。
func appleStorefrontCachedTitle(artist, album, title string) (string, bool) {
	if looseKeyPart(album) == "" {
		return "", false
	}
	key := appleStorefrontAlbumKey(artist, album) + "|" + titleCacheKeyPart(title)
	appleStorefrontTitleMu.Lock()
	defer appleStorefrontTitleMu.Unlock()
	if t, ok := appleStorefrontTitleCache[key]; ok {
		return t, true
	}
	t, ok := appleStorefrontTitleLegacy[key]
	return t, ok
}

// appleStorefrontCanonicalTitle:同一次商店遍历的**第二个产物** —— 这一条录音在原产地商店的曲名。
// 空 = 本地写法就是规范写法(绝大多数歌),或者压根没定位到这张专辑。
//
// Apple Music 国际区有时把日文歌的标签写成罗马字,而歌词源收录的是日文原名。已有的三条标题反查路
// (title-from-album / title-from-artist-search / 「署名 - 曲名」拆分重入)**全都拿本地标题当输入**,
// 本地标题正是坏掉的那个东西 —— 死结:要先有日文名才查得到日文名。
//
// appleStorefrontIdentitiesAndTitle 为了找署名,会按"专辑名 + 时长 + 跨文字系统曲名"
// (appleStorefrontTrackMatches)逐个商店定位到**这一条录音**,JP 那一轮就拿到了日文曲名 ——
// 顺手带出来,一次额外请求都不用多打就能解开死结。消费方见 enrich.go 标题反查那段的第三条路。
//
// **前提(已知边界)**:问哪些商店由 appleStorefrontsFor 按文字系统定,而这类歌的三项标签
// 全是罗马字 —— 把原产地商店带进来的,是**首轮某个源给回来的正文**(lyricSamples)。所以这条
// 只救得了"九个源里至少有一个给出了正文"的形状;**九源全空时手上没有任何原产地信号,这个死结仍然
// 解不开**。要覆盖那一档得穷举更多商店(每多一个就多一次 Search + 可能一次 lookup)。
// TestAppleStorefrontCanonicalTitleLive 的 lyricSamples 参数把这个前提钉在测试里了。
func appleStorefrontCanonicalTitle(ctx context.Context, artist, title, album string, durationSecs float64, lyricSamples []string) string {
	_, canonical, _ := appleStorefrontIdentitiesAndTitle(ctx, artist, title, album, durationSecs, lyricSamples)
	return canonical
}

// appleStorefrontIdentitiesAndTitle 是上面两个函数共用的本体:一次商店遍历,两个产物。complete:每个商店都问成了(搜索真的答了、
// 定位到的专辑真的取到了曲目表),或者两样都直接取自缓存;false 时没拿到的那部分只说明「没问成」,不是「查过、没有」。
func appleStorefrontIdentitiesAndTitle(ctx context.Context, artist, title, album string, durationSecs float64, lyricSamples []string) (names []string, canonicalTitle string, complete bool) {
	if looseKeyPart(album) == "" {
		return nil, "", true
	}
	// 署名的缓存键按 artist+album(不含 title):决定 iTunes 搜索结果和署名的是这两个,同一张
	// 专辑不同曲目该共用同一次查询结果,不必逐曲重查。第一首通过曲目核对就等于核实了这张专辑。
	// 曲名则必然是逐曲的,单独一个键(见 appleStorefrontTitleCache 头注)。
	key := appleStorefrontAlbumKey(artist, album)
	titleKey := key + "|" + titleCacheKeyPart(title)
	appleStorefrontArtistMu.Lock()
	cachedNames, namesOK := appleStorefrontArtistCache[key]
	appleStorefrontArtistMu.Unlock()
	appleStorefrontTitleMu.Lock()
	cachedTitle, titleOK := appleStorefrontTitleCache[titleKey]
	legacyTitle, legacyOK := appleStorefrontTitleLegacy[titleKey]
	appleStorefrontTitleMu.Unlock()
	legacyOK = legacyOK && !titleOK
	// **两样都命中**才能直接回。只有署名缓存(之前存下的,或同专辑另一首歌留下的)
	// 是不够的 —— 这一首的曲名还没查过,直接回等于把死结原样留着。
	if namesOK && titleOK {
		return cachedNames, cachedTitle, true
	}

	q := neturl.QueryEscape(artist + " " + album)
	seen := map[string]bool{normLoose(artist): true}
	// 专辑名只是曲名的单曲:别人的同名单曲专辑名、曲名都对得上,时长也常在容差内。署名对不上本地的,只有认得出是
	// 同一份录音换了文字写法(appleSameSingleByAnotherName)才收作别名。
	genericSingle := appleAlbumIsJustTheTitle(album, title)
	var out []string
	probed := false // 至少有一个商店真的定位到了专辑、取过它的曲目表
	complete = true // 每个商店都问成了(搜索真的答了、定位到的专辑真的取到了曲目表)
	stores, chineseFallback := appleStorefrontScanStorefronts(append([]string{artist, title, album}, lyricSamples...)...)
	chineseLocated := false
	// localDurations:本机同一张专辑听过的歌的时长,给按时长挑的曲目找反证用(appleStorefrontAlbumMismatch);用到时才取。
	var localDurations []float64
	localDurationsLoaded := false
	var hits []storefrontHit
	// rejectedTitles / rejectedArtists:这一轮因反证没用的曲名、因专辑对不上没收的署名(都按 normLoose),复核旧结论用。
	rejectedTitles, rejectedArtists := map[string]bool{}, map[string]bool{}
	for _, country := range stores {
		if chineseFallback[country] && chineseLocated {
			continue
		}
		bestID, bestScore := int64(0), 0
		rs, reached := itunesSearch(ctx, q, country)
		if !reached {
			complete = false // 被限流 / 冷却 / 网络失败:这个商店没问成,不能当「查过、没有」
			continue
		}
		var suffixOnly []itunesResult
		for _, r := range rs {
			if sc := albumScore(r.CollectionName, album); sc > 0 {
				if sc > bestScore {
					bestScore, bestID = sc, r.CollectionID
				}
			} else if appleStorefrontAlbumScore(r.CollectionName, album) > 0 {
				suffixOnly = append(suffixOnly, r)
			}
		}
		bySuffix := bestID == 0 && len(suffixOnly) > 0
		if bySuffix {
			bestID = appleStorefrontSuffixPick(artist, title, durationSecs, suffixOnly)
		}
		if bestID == 0 {
			continue
		}
		markLocated := func() {
			if appleChineseStorefront(country) {
				chineseLocated = true
			}
		}
		tracks := itunesLookupTracks(ctx, bestID, country)
		if len(tracks) == 0 {
			markLocated()
			complete = false // 定位到了专辑却没取到曲目表:lookup 没问成
			continue
		}
		probed = true
		hit := appleStorefrontPickTrack(title, durationSecs, tracks)
		if hit == nil {
			markLocated()
			log.Printf("lyrics: storefront %s: album %q matched %q by name only, none of its %d tracks is %q (%.0fs) — treated as a different album", country, album, artist, len(tracks), title, durationSecs)
			continue
		}
		h := storefrontHit{country: country, hit: *hit, tracks: tracks, cross: normLoose(hit.TrackName) != normLoose(title), titleOK: hit.TrackName != ""}
		if !h.cross {
			noteCatalogTitleForm(title, album, hit.TrackName, hit.ArtistName)
		}
		// 本地歌名是汉字 / 假名 / 谚文、店面曲名一个都没有(店面的译名),署名又跟本地同一种文字却对不上:多半是别人同名专辑里
		// 时长凑巧对上的一首,曲名不用、署名不收、不算定位到。见 09 章决策 520。
		if h.cross && appleStorefrontTranslatedTitle(title, hit.TrackName) && !appleStorefrontTranslatedCreditOK(artist, hit.ArtistName) {
			rejectedTitles[normLoose(hit.TrackName)] = true
			rejectedArtists[normLoose(hit.ArtistName)] = true
			log.Printf("lyrics: storefront %s: %q by %q picked for %q by %q by duration only is a translated title credited to another artist; treated as a different album", country, hit.TrackName, hit.ArtistName, title, artist)
			continue
		}
		if h.cross {
			// 按时长挑的:有反证就不用。专辑对不上的不算定位到了专辑(后面的中文区商店照问)、署名也不收;版本对不上的只不用曲名。
			if !localDurationsLoaded {
				localDurations, localDurationsLoaded = localAlbumTrackDurations(artist, album), true
			}
			switch appleStorefrontPickContradiction(title, album, durationSecs, *hit, tracks, localDurations) {
			case "album":
				rejectedTitles[normLoose(hit.TrackName)] = true
				rejectedArtists[normLoose(hit.ArtistName)] = true
				log.Printf("lyrics: storefront %s: %q by %q picked for %q (%.0fs) by duration only, but %d local tracks of %q mostly have no counterpart in %q; treated as a different album", country, hit.TrackName, hit.ArtistName, title, durationSecs, len(localDurations), album, hit.CollectionName)
				continue
			case "version":
				log.Printf("lyrics: storefront %s: %q (%q) picked for %q (%q) by duration only is another version; title not used", country, hit.TrackName, hit.CollectionName, title, album)
				h.titleOK = false
				rejectedTitles[normLoose(hit.TrackName)] = true
			case "named":
				log.Printf("lyrics: storefront %s: %q picked for %q by duration only, but %q lists a track by that name; title not used", country, hit.TrackName, title, hit.CollectionName)
				h.titleOK = false
				rejectedTitles[normLoose(hit.TrackName)] = true
				markLocated()
			default:
				markLocated()
			}
		} else {
			markLocated()
		}
		hits = append(hits, h)
		n := normLoose(hit.ArtistName)
		if hit.ArtistName == "" || n == "" || seen[n] {
			continue
		}
		if (genericSingle || bySuffix) && !lyricSourceArtistMatches(hit.ArtistName, artist) &&
			!appleSameSingleByAnotherName(hit.ArtistName, artist, hit.TrackTimeMillis/1000, durationSecs) {
			log.Printf("lyrics: storefront %s: single %q by %q has a same-title track by %q, not taken as an alias", country, album, artist, hit.ArtistName)
			continue
		}
		seen[n] = true
		out = append(out, hit.ArtistName)
	}

	// 规范曲名:按商店顺序取第一个跟本地写法不同、能用的。商店按 appleStorefrontsFor 的顺序问,原产地排在基线 CN/US 之后,
	// 而真正"换了文字系统"的写法只会出现在原产地那一份。要在署名去重之前收齐:本地署名本来就对时(「Mrs. GREEN APPLE」
	// 在哪个商店都这么写),署名那段的 continue 会跳过整条 hit。
	for _, h := range hits {
		if !h.cross || !h.titleOK {
			continue
		}
		if appleStorefrontPickShadowed(title, h, hits) {
			rejectedTitles[normLoose(h.hit.TrackName)] = true
			log.Printf("lyrics: storefront %s: %q (%.0fs) picked for %q by duration only is another track of the album where %q was found by name; title not used", h.country, h.hit.TrackName, h.hit.TrackTimeMillis/1000, title, title)
			continue
		}
		canonicalTitle = h.hit.TrackName
		break
	}
	// 复核旧结论:旧曲名这一轮又挑到了、被反证挡下才换成这一轮的结论;别的情况(这一轮没挑到它、店面曲库变了、没问日区)
	// 原样留着,署名也只去掉这一轮被专辑反证挡下的那几位。
	// 旧署名被这一轮挡下、去掉后一个不剩(pruned)也要落盘:只记空结果的话盘上那份不变,下个进程照旧读到。
	pruned := false
	if legacyOK {
		if !rejectedTitles[normLoose(legacyTitle)] {
			canonicalTitle = legacyTitle
		}
		if namesOK {
			out = mergeStorefrontNames(cachedNames, out, rejectedArtists)
			pruned = len(out) == 0 && len(cachedNames) > 0
		}
	}
	// 这一轮什么都没收、又有旧署名被这一轮挡下:旧署名去掉挡下的那几位记回去。
	if namesOK && !legacyOK && len(out) == 0 {
		if kept := mergeStorefrontNames(cachedNames, nil, rejectedArtists); len(kept) < len(cachedNames) {
			out, pruned = kept, true
		}
	}

	appleStorefrontArtistMu.Lock()
	// 有商店没问成、又什么都没查到时连内存也不记:记下空结果,这个常驻进程余下的时间里就不会再问了。
	if len(out) > 0 || complete || pruned {
		appleStorefrontArtistCache[key] = out
	}
	// 查空不算脏 —— 空值不落盘,下一个进程还能再试一次,理由同 mbPrimaryNameCache。
	if len(out) > 0 || pruned {
		appleStorefrontArtistDirty = true
	}
	appleStorefrontArtistMu.Unlock()
	saveAppleStorefrontArtistCache()
	// 规范曲名的结论要么是查到了一个(canonicalTitle 非空),要么是每个商店都问成了、确实都跟本地写法一样。
	// 原产地商店(排在 CN / US 之后)被限流没问成时,空串不能记:那会把「本地写法就是规范的」永久落盘,
	// 标题反查对这首歌从此失效(日文歌最常见的形状)。
	// 复核旧结论时,定位到过专辑或每个商店都问成了就落定;都没问成就留着下次再复核。
	if (probed && (canonicalTitle != "" || complete)) || (legacyOK && complete) {
		// 空串也记(含义:查过了,本地写法就是规范的),理由见 appleStorefrontTitleCache 头注。
		appleStorefrontTitleMu.Lock()
		appleStorefrontTitleCache[titleKey] = canonicalTitle
		delete(appleStorefrontTitleLegacy, titleKey)
		appleStorefrontTitleDirty = true
		appleStorefrontTitleMu.Unlock()
		saveAppleStorefrontTitleCache()
	}
	return out, canonicalTitle, complete
}

// appleStorefrontScanStorefronts:区服遍历问哪些商店。appleStorefrontsFor 那几个照问;样本里有以汉字为主的,再把三个中文区里
// 还没在列的接在后面(chineseOriginStorefronts 的顺序),标成兜底:前面的中文区商店已经定位到这张专辑时就不问 —— 华语歌的
// 曲库分在 CN / TW / HK,港台歌手的专辑大陆商店多半没有,简繁看不出是哪个;大陆商店有的歌一个请求都不多。见 09 章决策 243。
func appleStorefrontScanStorefronts(samples ...string) (stores []string, chineseFallback map[string]bool) {
	stores = appleStorefrontsFor(samples...)
	for _, c := range chineseOriginStorefronts(samples...) {
		u := strings.ToUpper(c)
		if slices.Contains(stores, u) {
			continue
		}
		if chineseFallback == nil {
			chineseFallback = map[string]bool{}
		}
		stores = append(stores, u)
		chineseFallback[u] = true
	}
	return stores, chineseFallback
}

// appleStorefrontAlbumScore:区服遍历在一个商店的搜索结果里定位专辑用的分。albumScore 不数「 - Single」「 - EP」后缀,
// 同一张单曲在原产地商店换了文字写法(本地罗马字、原产地商店里是日文)时一个词元都不共享;两边带同一个后缀时记 1 分,
// 让它仍能被定位,1 分的几张里挑哪张、是不是这首歌由调用方按曲名、时长挑曲目和各道反证来判。只用在这里,打分层不用。
// 见 09 章决策 507。
func appleStorefrontAlbumScore(candidate, local string) int {
	if sc := albumScore(candidate, local); sc > 0 {
		return sc
	}
	bc, bl := trimSingleOrEPSuffix(candidate), trimSingleOrEPSuffix(local)
	if bc == candidate || bl == local || symbolOnlyName(candidate) || symbolOnlyName(local) {
		return 0
	}
	if strings.EqualFold(strings.TrimSpace(strings.TrimSpace(candidate)[len(bc):]), strings.TrimSpace(strings.TrimSpace(local)[len(bl):])) {
		return 1
	}
	return 0
}

// appleStorefrontTranslatedTitle:本地歌名去掉括号段后有汉字 / 假名 / 谚文,店面曲名一个都没有:店面那份是商店的译名或罗马字,
// 只凭时长认出来,专辑名和曲名都没有共同的字。纯函数。见 09 章决策 520。
func appleStorefrontTranslatedTitle(local, storefront string) bool {
	return containsCJKScript(stripParens(local)) && !containsCJKScript(storefront)
}

// appleStorefrontTranslatedCreditOK:译名那首的署名能不能收作别名:跟本地对得上,或者一个是 CJK 文字、一个不是(中文名对英文名)。
// 同一种文字的另一个名字(「Beyond」对「Cody Carpenter」)不收。纯函数。
func appleStorefrontTranslatedCreditOK(local, credit string) bool {
	return lyricSourceArtistMatches(credit, local) || artistScriptDiffers(local, credit)
}

// appleStorefrontSuffixPick:一个商店的搜索结果里只有靠「 - Single」「 - EP」后缀对上的专辑时(cands,按搜索结果顺序),
// 定位哪一张。这些全是同分,同一位歌手的别的单曲、别人的翻唱单曲常排在一起,不能只取第一张:先只看自己那首歌
// (搜索结果是曲目)过得了 appleStorefrontTrackMatches 的,署名对得上本地的优先,再取时长最近的,再取排前面的;
// 一张都过不了时退回第一张,交给后面挑曲目和各道反证。见 09 章决策 508。
//
// 冠军的曲名跟本地不同(只靠跨文字 + 时长认出来)时,同一署名档里曲名不同的亚军时长误差咬得太紧
// (差距 ≤ appleStorefrontTrackAmbiguityMarginSecs)就交回 0,这个商店当没定位到,跟 appleStorefrontPickTrack
// 在专辑内的弃权同一道规矩。见 09 章决策 511。
func appleStorefrontSuffixPick(artist, title string, durationSecs float64, cands []itunesResult) int64 {
	type scored struct {
		i     int
		other bool
		diff  float64
	}
	var ok []scored
	best := -1
	for i, r := range cands {
		if !appleStorefrontTrackMatches(title, durationSecs, r) {
			continue
		}
		c := scored{i: i, other: !lyricSourceArtistMatches(r.ArtistName, artist)}
		if durationSecs > 0 {
			c.diff = math.Abs(r.TrackTimeMillis/1000 - durationSecs)
		}
		ok = append(ok, c)
		if best < 0 || (ok[best].other && !c.other) || (c.other == ok[best].other && c.diff < ok[best].diff) {
			best = len(ok) - 1
		}
	}
	if best < 0 {
		return cands[0].CollectionID
	}
	champ := ok[best]
	champName := normLoose(cands[champ.i].TrackName)
	if champName != normLoose(title) {
		for _, c := range ok {
			if c.i != champ.i && c.other == champ.other && normLoose(cands[c.i].TrackName) != champName &&
				c.diff-champ.diff <= appleStorefrontTrackAmbiguityMarginSecs {
				return 0
			}
		}
	}
	return cands[champ.i].CollectionID
}

func appleChineseStorefront(country string) bool {
	return country == "CN" || country == "TW" || country == "HK"
}

// appleStorefrontTrackMatches:挑中的那张专辑里,这一条曲目是不是本地正在放的这首歌。有时长就以时长为主
// (同名不同歌很难恰好一样长),曲名要么归一相等、要么跨文字系统(同一录音在不同商店用不同文字写的曲名);
// 没有时长时只能要求曲名归一相等。跨文字系统按去掉括号部分之后比(crossScriptBase):只有括号里的客串者
// 名单是假名的别的曲目不算。本地曲名打了码(「****」)时,跟它逐字对得上的(titleMaskCompatible)按跨文字系统那一档算。
//
// 两档的时长容差**故意不同**:
//   - 同名那一档手里有曲名证据,时长只是除重用的,用 appleTitleSearchDurationTolerance
//     (max(4s, 3%)) —— 绝大多数歌走的就是这一档。
//   - 跨文字系统那一档**没有任何曲名证据**(artistScriptDiffers 对"中文本地标签 vs 英文商店标签"
//     恒真),生死全掌在时长手里 —— 而它认的本就是"同一份母带在另一个商店的另一种写法",时长应当几乎
//     逐秒相同。实测几个真实跨文字系统案例的误差都在 0.2s 以内;本机库 41 个"同一录音、本地标签 vs 商店"
//     样本的漂移 p50=0.026s、p95=0.75s、最大 3.16s。而 3% 那一档在 5 分半的曲子上是 ±9.87s —— 比真实
//     漂移大一个数量级,多出来的那一大截容差不提供任何辨识力,只负责把同专辑里时长相近的别的歌放进来。
//     故这一档单独用下面那个紧得多的常量。
func appleStorefrontTrackMatches(localTitle string, durationSecs float64, t itunesResult) bool {
	want := normLoose(localTitle)
	masked := titleMaskCompatible(localTitle, t.TrackName)
	if want == "" && !masked {
		return false
	}
	sameTitle := normLoose(t.TrackName) == want
	if durationSecs <= 0 {
		return sameTitle
	}
	if t.TrackTimeMillis <= 0 {
		return false
	}
	diff := math.Abs(t.TrackTimeMillis/1000 - durationSecs)
	if sameTitle {
		return diff <= appleTitleSearchDurationTolerance(durationSecs)
	}
	return (crossScriptBase(localTitle, t.TrackName) || masked) && diff <= appleStorefrontCrossScriptToleranceSecs
}

// appleStorefrontCrossScriptToleranceSecs:跨文字系统那一档(曲名对不上、只能靠时长认人)的时长容差。
// 取值依据见 appleStorefrontTrackMatches 头注的实测:真实同一录音的跨商店漂移实测全部 ≤ 0.2s,
// 全库 41 个样本 p95=0.75s、最大 3.16s。4s 是在实测上限上再留一截余地,同时也正好是
// appleTitleSearchDurationTolerance 自己的下限 —— 换句话说:**短于 133s 的曲子两档容差一样**,
// 只有长曲子失去 3% 那一档放宽(而那正是同专辑内撞车风险最高的区间)。
const appleStorefrontCrossScriptToleranceSecs = 4.0

// appleStorefrontTrackAmbiguityMarginSecs:亚军(**曲名跟冠军不同**的那些候选里最接近的一个)
// 跟冠军的误差差距小于这个值,就判"分不出是哪首"、整体弃权。跟 netease.go 的
// bestAlbumTrackAmbiguityMarginSecs 同一个值、同一个理由:弃权只是"这轮兜底不出结果",
// 上层还有别的反查路径和别的源兜着,代价远小于给出一首错歌。
const appleStorefrontTrackAmbiguityMarginSecs = 0.5

// appleStorefrontPickTrack:从这张专辑的曲目表里挑出"本地正在放的那一条录音"。挑不出返回 nil,
// 调用方把这张专辑当成"同名的另一张"跳过。
//
// 两档判据,跟 netease.go 的 bestAlbumTrackByDurationDetailed 同一套(同一件事两条路径
// 不该一严一松):
//
//	① 曲名归一相等且过时长闸 → 铁证,直接取第一条。
//	② 只剩跨文字系统一档(没有曲名证据、完全靠时长)→ 扫完全表取时长最近的;若有一条
//	  **曲名不同**的亚军咬得太紧(差距 ≤ appleStorefrontTrackAmbiguityMarginSecs),就弃权 ——
//	  专辑曲目表按**曲序**排列、跟像不像无关,不能只看"第一条落在容差内"。
//
// 同名重复(同一首歌在一张专辑里出现两次)不算歧义 —— 它们给出的规范曲名本就是同一个,
// 选哪条都一样。
func appleStorefrontPickTrack(localTitle string, durationSecs float64, tracks []itunesResult) *itunesResult {
	want := normLoose(localTitle)
	if want == "" && !strings.Contains(localTitle, "*") {
		return nil
	}
	// ① 曲名铁证优先。
	for i := range tracks {
		if want != "" && normLoose(tracks[i].TrackName) == want && appleStorefrontTrackMatches(localTitle, durationSecs, tracks[i]) {
			return &tracks[i]
		}
	}
	// ② 只剩时长可信。best/runner 的维护方式跟 bestAlbumTrackByDurationDetailed 逐行对应:
	// 冠军被换掉时旧冠军要**降级成亚军候选**,不然先出现的那条会被静默忘掉。
	best := -1
	bestDiff, runnerDiff := math.Inf(1), math.Inf(1)
	for i := range tracks {
		if !appleStorefrontTrackMatches(localTitle, durationSecs, tracks[i]) {
			continue
		}
		d := math.Abs(tracks[i].TrackTimeMillis/1000 - durationSecs)
		switch {
		case d < bestDiff:
			if best >= 0 && normLoose(tracks[best].TrackName) != normLoose(tracks[i].TrackName) && bestDiff < runnerDiff {
				runnerDiff = bestDiff
			}
			best, bestDiff = i, d
		// best >= 0 是显式守卫。实际上走不到(bestDiff 初值 +Inf、d 恒为有限,第一条过闸的
		// 必定落进上一个 case),但不写的话这行的安全性要靠"想一想 Inf"才能证明 ——
		// 哪天容差那几行改动就是一个越界 panic。
		case best >= 0 && normLoose(tracks[i].TrackName) != normLoose(tracks[best].TrackName) && d < runnerDiff:
			runnerDiff = d
		}
	}
	if best < 0 || runnerDiff-bestDiff <= appleStorefrontTrackAmbiguityMarginSecs {
		return nil
	}
	return &tracks[best]
}

// appleStorefrontsFor:按文字系统决定问哪些商店。
// 基线 CN / US;样本(署名 / 曲名 / 专辑名 + 首轮歌词正文片段)里假名 → JP、谚文 → KR、西里尔 → RU、泰文 → TH、
// 繁体汉字(toSimplified 会改动) → TW。最多再加两个商店:每多一个就多一次 Search(命中再一次 lookup),按专辑只算一次。
// 这是**全仓唯一**的商店列表来源:apple.go 的两条匹配路径、albumhint.go 的候选查询、
// appleTitleSearchIdentities 都走这里(各调用点按自己手上的样本各算一次),别再各自写死 CN/US,
// 免得"同一首歌在这条路径上问了 JP、在那条路径上没问"这种不一致。代价是非拉丁文字系统的歌请求数
// 会从 2 个商店涨到最多 4 个 —— iTunes Search 限速不宽松,这几条路径都各自有缓存兜着。
// 歌词正文也算样本,是因为标签常是罗马字 / 英文(日文歌的三项标签可能全是拉丁字母),只有词是日文。
func appleStorefrontsFor(samples ...string) []string {
	out := []string{"CN", "US"}
	seen := map[string]bool{"CN": true, "US": true}
	add := func(c string) {
		if !seen[c] && len(out) < 4 {
			seen[c] = true
			out = append(out, c)
		}
	}
	for _, sample := range samples {
		switch dominantScript(sample) {
		case scriptKana:
			add("JP")
		case scriptHangul:
			add("KR")
		case scriptCyrillic:
			add("RU")
		case scriptThai:
			add("TH")
		case scriptHan:
			if toSimplified(sample) != sample {
				add("TW")
			}
		}
	}
	return out
}

// lyricSamplesForStorefront:给 appleStorefrontsFor 当文字系统样本的首轮歌词正文片段(每条最多 300 个字符,最多 3 条)。
func lyricSamplesForStorefront(results []scoredLyricCandidateResult) []string {
	var out []string
	for _, r := range results {
		if r.Lyrics == "" {
			continue
		}
		rs := []rune(r.Lyrics)
		if len(rs) > 300 {
			rs = rs[:300]
		}
		out = append(out, string(rs))
		if len(out) >= 3 {
			break
		}
	}
	return out
}

// appleTitleSearchIdentities 给歌词检索再多一个**查询身份**来源:拿本地的曲名(+时长)去
// iTunes 全文搜索里找**这一条录音**,采用它在 Apple 目录里的署名。跟上面两条的分工:
//   - appleCatalogSearchIdentities 要**锚点**(本地是从 Apple Music 播放、带 uniqueIdentifier);
//   - appleStorefrontArtistIdentities 要**专辑名**(靠专辑名精确定位到 collectionId);
//   - 这一条两样都不要,只要曲名 —— 正是浏览器播 YouTube Music 那条路的形状:MV 常常不报
//     专辑名,而 YT Music 的 zh-HK 界面会把艺人名**本地化**(英文艺名报成中文译名,
//     而歌词源的曲库按原名收录,本地化名字全部查不到)。
//
// 怎么防"同名不同歌"把别人的署名塞进来(这条没有专辑证据,是三条里最弱的,所以门最严):
//   - 曲名**归一后必须完全相等**(normLoose),不是 looseContains 那种包含关系;
//   - 本地有时长时,iTunes 那条的 trackTimeMillis 必须在 appleTitleSearchDurationTolerance 之内;本地没时长时
//     只信第一条同名的,本地有专辑名时只看专辑对得上的(appleTitleSearchAlbumMatches)。
//   - 只拿曲名搜出来的那批(没有艺人名作证据)更严:本地有专辑名时专辑必须对得上,专辑名和时长都没有就不采 ——
//     只凭曲名,另一位艺人的同名歌照样过得去,见 09 章决策 183。
//   - 最多两个署名(appleTitleSearchMaxIdentities),跟本地写法 normLoose 相同的剔掉;
//   - **本地署名与 iTunes 署名必须一个含 CJK、一个不含**(artistScriptDiffers):这条来源要救的
//     形状是"平台把艺人名翻译/本地化了"(中文译名 与 英文原名),跨文字系统正是这种情形的签名;同一文字
//     系统里名字对不上,更可能是**另一位艺人的同名歌**(尤其 Outro / Intro / 序曲 这类通用曲名的
//     器乐段,本地本来就没有歌词,别名轮再拿别人的同名歌去查只会把错的词安上去)。
//
// 查询词先用「艺人 + 曲名」(iTunes 对认不出的艺人 token 容忍度不错,实测带中文译名的查询照样
// 把原名那条排在前面),一个都没挑出来再用裸曲名试一次。
// 只当**检索身份**用、绝不回写 canonical_artist / 展示字段 —— 跟另两条同一条纪律。
// 缓存只在内存(按 艺人|曲名|专辑|时长取整):它只在别名轮触发时才被调用,而 search-lyrics 是
// 一次性进程,落盘收益不大;查空也缓存 —— 同一首歌同一进程里别名轮最多重进几次,不必每次
// 都再打两次 iTunes。
const (
	appleTitleSearchMaxIdentities = 2
	// appleTitleSearchMinDurationSecs:本地时长短于它的不问。抽样库里"九源全空"的 48 条曲目,
	// 多是 Outro / Intro / Doxology / 序曲 这类几十秒的器乐段 —— 它们本来就没有词,而通用曲名 +
	// 几十秒的时长在 iTunes 里最容易撞上另一位艺人的同名段(实测撞出过);真正有词、艺人名又被本地化的歌
	// 几乎不会短于 75 秒。
	appleTitleSearchMinDurationSecs = 75
)

// appleTitleSearchDurationTolerance:本地时长与 iTunes 那条允许差多少秒。取 max(4s, 3%):
// MediaSession 报的时长偶有零点几秒的抖动,专辑版与 MV 版通常相同或只差几秒;再宽就会
// 开始放进同名的另一首歌。
func appleTitleSearchDurationTolerance(durationSecs float64) float64 {
	return math.Max(4, durationSecs*0.03)
}

var (
	appleTitleSearchIdentityMu    sync.Mutex
	appleTitleSearchIdentityCache = map[string][]string{}
)

func appleTitleSearchIdentities(ctx context.Context, artist, title, album string, durationSecs float64) []string {
	if strings.TrimSpace(title) == "" {
		return nil
	}
	key := looseKeyPart(artist) + "|" + looseKeyPart(title) + "|" + looseKeyPart(album) + "|" + fmt.Sprintf("%.0f", durationSecs)
	appleTitleSearchIdentityMu.Lock()
	if v, ok := appleTitleSearchIdentityCache[key]; ok {
		appleTitleSearchIdentityMu.Unlock()
		return v
	}
	appleTitleSearchIdentityMu.Unlock()

	var out []string
	allReached := true
	storefronts := appleStorefrontsFor(artist, title)
	queries := []string{strings.TrimSpace(artist + " " + title)}
	if v := appleTitleSearchArtistVariant(artist); v != "" {
		queries = append(queries, v+" "+title)
	}
	for _, q := range append(queries, title) {
		var results []itunesResult
		for _, country := range storefronts {
			rs, reached := itunesSearch(ctx, neturl.QueryEscape(q), country)
			if !reached {
				allReached = false
			}
			results = append(results, rs...)
		}
		var form catalogForm
		out, form = pickAppleTitleSearchIdentitiesAndForm(results, artist, title, album, durationSecs, q == title)
		noteCatalogTitleForm(title, album, form.title, form.artist)
		if len(out) > 0 {
			break
		}
	}
	if len(out) > 0 {
		log.Printf("lyrics: apple title-search identities for %q - %q (%.1fs): %v", artist, title, durationSecs, out)
	}
	// 有请求没问成(iTunes 403 之后的冷却期里 itunesSearch 直接返回空)时查空的结果不缓存:不区分「没问成」和
	// 「确实没有」的话,这首歌的救急身份在这个常驻进程里就一直拿不到了。
	if len(out) > 0 || allReached {
		appleTitleSearchIdentityMu.Lock()
		appleTitleSearchIdentityCache[key] = out
		appleTitleSearchIdentityMu.Unlock()
	}
	return out
}

// appleTitleSearchArtistVariant:署名带间隔号(外文译名)、又用「和」连着几个人时(「扎克·埃夫隆和赞达亚」),把「和」换成空格的
// 写法:iTunes 认不出粘在一起的「埃夫隆和赞达亚」,拆开就搜得到。不是这种形状返回空串。只多一个查询词,挑选的几道门不变。
// 纯函数。见 09 章决策 205。
func appleTitleSearchArtistVariant(artist string) string {
	if !strings.ContainsAny(artist, "·・•") || !strings.Contains(artist, "和") {
		return ""
	}
	v := strings.Join(strings.Fields(strings.ReplaceAll(artist, "和", " ")), " ")
	if v == "" || v == strings.TrimSpace(artist) {
		return ""
	}
	return v
}

// pickAppleTitleSearchIdentities 是 appleTitleSearchIdentities 的挑选逻辑,纯函数、可单测:
// 见那边头注里的几道门。titleOnly:这批结果是只拿曲名搜出来的。
func pickAppleTitleSearchIdentities(results []itunesResult, artist, title, album string, durationSecs float64, titleOnly bool) []string {
	out, _ := pickAppleTitleSearchIdentitiesAndForm(results, artist, title, album, durationSecs, titleOnly)
	return out
}

// pickAppleTitleSearchIdentitiesAndForm 同 pickAppleTitleSearchIdentities,另外交回过了曲名、专辑、时长几道门,署名对得上本地
// 或跟本地不同文字的那几条里,第一条跟本地只差繁简写法(catalogTitleFormWorth)的歌名,和第一条跟本地只差繁简写法的署名;
// 没有的那一栏是空串,只有署名时歌名填本地那份。纯函数。
func pickAppleTitleSearchIdentitiesAndForm(results []itunesResult, artist, title, album string, durationSecs float64, titleOnly bool) (out []string, form catalogForm) {
	want := normLoose(title)
	if want == "" {
		return nil, form
	}
	if titleOnly && album == "" && durationSecs <= 0 {
		return nil, form
	}
	needAlbum := album != "" && (titleOnly || durationSecs <= 0)
	if durationSecs > 0 && durationSecs < appleTitleSearchMinDurationSecs {
		return nil, form
	}
	seen := map[string]bool{normLoose(artist): true}
	for _, r := range results {
		if normLoose(r.TrackName) != want {
			continue
		}
		if needAlbum && !appleTitleSearchAlbumMatches(r.CollectionName, album) {
			continue
		}
		if durationSecs > 0 {
			if r.TrackTimeMillis <= 0 {
				continue
			}
			if math.Abs(r.TrackTimeMillis/1000-durationSecs) > appleTitleSearchDurationTolerance(durationSecs) {
				continue
			}
		} else if len(out) >= 1 {
			// 没有时长可核:只信第一条同名的,再多就是在猜。
			break
		}
		if lyricSourceArtistMatches(r.ArtistName, artist) || artistScriptDiffers(artist, r.ArtistName) {
			if form.title == "" {
				form.title = catalogTitleFormWorth(title, r.TrackName)
			}
			if form.artist == "" {
				form.artist = catalogTitleFormWorth(artist, r.ArtistName)
			}
		}
		n := normLoose(r.ArtistName)
		if r.ArtistName == "" || n == "" || seen[n] {
			continue
		}
		if !artistScriptDiffers(artist, r.ArtistName) {
			continue
		}
		seen[n] = true
		out = append(out, r.ArtistName)
		if len(out) >= appleTitleSearchMaxIdentities {
			break
		}
	}
	if form.title == "" && form.artist != "" {
		form.title = title
	}
	return out, form
}

// appleTitleSearchAlbumMatches:iTunes 那条的专辑名跟本地专辑名繁简归一后相等或互相包含(「Last Night」
// 对「Last Night - Single」)。
func appleTitleSearchAlbumMatches(collection, album string) bool {
	a, c := normLoose(toSimplified(album)), normLoose(toSimplified(collection))
	return a != "" && c != "" && (a == c || strings.Contains(c, a) || strings.Contains(a, c))
}

// artistScriptDiffers:两个署名是否一个含 CJK(汉字 / 假名 / 谚文)、一个完全不含。这是
// "平台把艺人名本地化了"的签名(王子 与 Prince、迈克尔·杰克逊 与 Michael Jackson),也是
// appleTitleSearchIdentities 敢采用一个字面上毫无关系的署名的唯一理由;同文字系统内的不同
// 名字不采(多半是另一位艺人的同名歌)。本地署名为空时按"不同"处理 —— 那时没有可比的对象,
// 交给调用方前面的守卫。
func artistScriptDiffers(local, candidate string) bool {
	if strings.TrimSpace(local) == "" {
		return true
	}
	return containsCJKScript(local) != containsCJKScript(candidate)
}

func containsCJKScript(s string) bool {
	for _, r := range s {
		if isCJKScriptRune(r) {
			return true
		}
	}
	return false
}

// dedupeArtistIdentities 把几组"换个名字再搜一遍"的候选身份按 normLoose 去重后串成一条
// 列表,保留各组内部的原有顺序。给 scoredLyricCandidatesStreaming 用:Apple 目录锚点那
// 一组和 retryArtistIdentities 那一组完全可能给出同一个名字(比如手工别名表里恰好登记过
// 同一位歌手),不去重就是同一个查询词白跑一整轮全源抓取(每轮 20 秒兜底)。
//
// 同一个名字出现在几组里时留第一次出现的那个,出处跟着它走。
func dedupeArtistIdentities(groups ...[]artistIdentity) []artistIdentity {
	seen := map[string]bool{}
	var out []artistIdentity
	for _, g := range groups {
		for _, id := range g {
			n := normLoose(id.name)
			if id.name == "" || n == "" || seen[n] {
				continue
			}
			seen[n] = true
			out = append(out, id)
		}
	}
	return out
}

// appleTrackParamRe:Apple Music 单曲链接里的曲目参数(…/album/<名>/<专辑 id>?i=<曲目 id>)。
var appleTrackParamRe = regexp.MustCompile(`[?&]i=(\d+)`)

// appleCatalogIDFromURL 从 Apple Music 单曲链接里取曲目目录 ID,不是这个形状返回空串。纯函数,便于单测。
func appleCatalogIDFromURL(u string) string {
	if m := appleTrackParamRe.FindStringSubmatch(u); m != nil {
		return m[1]
	}
	return ""
}
